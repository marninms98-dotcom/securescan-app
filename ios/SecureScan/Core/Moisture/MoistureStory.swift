//
//  MoistureStory.swift
//  SecureScan
//
//  "Where the water went" (docs/MOISTURE.md): the model's story in plain words,
//  rebuilt with every reading - where the leak is, what each room got, how many
//  readings back it, and where to measure next. Same lines as
//  web/moisture-engine.js story. Foundation + simd only - unit tested.
//

import Foundation
import simd

extension MoistResult {
    func story() -> [String] {
        let inp = input, g = grid, w = wetness, damp = MoistScale.dampLevel
        let travel = travelDistance()
        var lines: [String] = []
        func name(_ k: Int) -> String {
            k >= 0 && k < inp.rooms.count && !inp.rooms[k].name.isEmpty ? inp.rooms[k].name : "the room next door"
        }
        func sideRoom(_ wall: Int, _ side: MoistSide?, _ along: Double) -> Int {
            guard wall >= 0, wall < inp.walls.count, let s = side, s != .cavity else { return -1 }
            let wl = inp.walls[wall]
            return MoistModel.roomIndex(inp, at: wl.point(along: along) + wl.normal * (s.sign * 0.15))
        }
        for s in sources {
            guard let l = s.loc else { continue }
            let label = s.source.label.isEmpty ? "Leak" : s.source.label
            if l.surface == .floor {
                lines.append("\(label): on the floor of \(name(l.room)). The model spreads it across the floor and stops it at walls and raised thresholds.")
                continue
            }
            let ra = sideRoom(l.wall, .a, l.along), rb = sideRoom(l.wall, .b, l.along)
            let mm = Int((l.height * 100).rounded()) * 10
            let between = ra >= 0 && rb >= 0 && ra != rb ? "the wall between \(name(ra)) and \(name(rb))" : "a wall of \(name(ra >= 0 ? ra : rb))"
            if l.surface == .cavity {
                lines.append("\(label): inside \(between), about \(mm) mm up. The model runs it down inside the wall and out under the skirting on both sides; the readings on each side decide how much that side got.")
            } else {
                lines.append("\(label): on the \(name(l.side == .a ? ra : rb)) side of \(between), about \(mm) mm up, running down that face.")
            }
        }
        struct Room { var cells = 0, reach = 0.0, wallTop = 0.0, wet = 0, dry = 0, n = 0 }
        var rooms = Array(repeating: Room(), count: inp.rooms.count)
        for i in 0..<g.count where w[i] >= damp {
            let c = g.cells[i]
            if c.surface == .floor, c.room >= 0, c.room < rooms.count {
                rooms[c.room].cells += 1
                if travel[i].isFinite { rooms[c.room].reach = max(rooms[c.room].reach, travel[i]) }
            } else if c.surface == .face {
                let k = sideRoom(c.wall, c.side, c.along)
                if k >= 0 && k < rooms.count { rooms[k].wallTop = max(rooms[k].wallTop, c.z + g.h / 2) }
            }
        }
        for c in constraints {
            guard case .reading = c.origin else { continue }
            let l = c.loc
            let k = l.surface == .floor ? l.room : l.surface == .face ? sideRoom(l.wall, l.side, l.along) : -1
            guard k >= 0, k < rooms.count else { continue }
            rooms[k].n += 1
            if c.lo >= damp { rooms[k].wet += 1 } else if c.hi < damp { rooms[k].dry += 1 }
        }
        for (k, r) in rooms.enumerated() {
            let area = Double(r.cells) * g.h * g.h
            if area < 0.1 && r.wallTop < 0.1 && r.dry == 0 { continue }
            var bits: [String] = []
            if area >= 0.1 {
                bits.append("wet floor about \(String(format: "%.1f", area)) m², reaching about \(String(format: "%.1f", (r.reach * 10).rounded() / 10)) m from the leak")
            } else {
                bits.append("the floor stays dry")
            }
            if r.wallTop >= 0.1 { bits.append("walls damp up to about \(Int((r.wallTop * 10).rounded()) * 100) mm") }
            var rd: String
            if r.n > 0 {
                let mid = r.n - r.wet - r.dry
                let parts = [r.wet > 0 ? "\(r.wet) damp or wet" : "", r.dry > 0 ? "\(r.dry) dry" : "", mid > 0 ? "\(mid) borderline" : ""].filter { !$0.isEmpty }
                rd = "\(r.n) reading\(r.n == 1 ? "" : "s") here (\(parts.joined(separator: ", ")))"
            } else {
                rd = "no readings here yet, so this is the model's guess"
            }
            rd = rd.prefix(1).uppercased() + rd.dropFirst()
            lines.append("\(name(k)): \(bits.joined(separator: "; ")). \(rd).")
        }
        if let nx = nextReading() { lines.append("Next: " + nx.message) }
        return lines
    }
}
