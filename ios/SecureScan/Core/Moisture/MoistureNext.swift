//
//  MoistureNext.swift
//  SecureScan
//
//  "Measure here next" (docs/MOISTURE.md): the one spot where a reading would teach
//  the map the most, so the scoper knows where to put the meter next. Same rule as
//  web/moisture-engine.js nextReading. Foundation + simd only - unit tested.
//

import Foundation
import simd

struct MoistNextReading: Equatable {
    var surface: MoistSurface
    var pos: MoistVec          // plan point (floor: the spot; wall: on the wall line)
    var height: Double         // 0 on the floor
    var wallId: String?
    var side: MoistSide?
    var along: Double?
    var roomId: String?
    var distance: Double       // to the nearest reading, capped at 3 m
    var wetness: Double
    /// The unmeasured side of the wall the leak is in.
    var otherSide: Bool = false
    var message: String
}

extension MoistResult {
    /// Among the cells the map only estimates and thinks are at least half-way to damp, the one furthest from
    /// any reading, favouring the damp edge. Floors (at least 0.25 m off the skirting) and the bottom 0.6 m of
    /// wall faces. Nil when every likely-wet area has a reading within 0.8 m.
    func nextReading() -> MoistNextReading? {
        let g = grid, w = wetness, damp = MoistScale.dampLevel, wet = MoistScale.wetLevel
        // Points are taken on the side of the wall they are on, and a different room counts as further away: the
        // other side of a wall is a different place to measure, even though it is only a wall's thickness away.
        func sidePt(_ pos: MoistVec, _ z: Double, _ wall: Int, _ side: MoistSide?) -> SIMD3<Double> {
            if wall >= 0, wall < input.walls.count, let sd = side, sd != .cavity {
                let q = pos + input.walls[wall].normal * (sd.sign * 0.3)
                return SIMD3(q.x, q.y, z)
            }
            return SIMD3(pos.x, pos.y, z)
        }
        func roomOf(_ pos: MoistVec, _ wall: Int, _ side: MoistSide?) -> Int {
            if wall >= 0, wall < input.walls.count, let sd = side, sd != .cavity {
                return MoistModel.roomIndex(input, at: pos + input.walls[wall].normal * (sd.sign * 0.15))
            }
            return MoistModel.roomIndex(input, at: pos)
        }
        func at(_ i: Int) -> SIMD3<Double> {
            let c = g.cells[i]
            return c.surface == .face ? sidePt(c.pos, c.z, c.wall, c.side) : SIMD3(c.pos.x, c.pos.y, c.surface == .floor ? 0 : c.z)
        }
        var known: [(p: SIMD3<Double>, room: Int)] = []
        var measuredFaces = Set<String>()
        for c in constraints where !c.isScoper {
            let l = c.loc
            let wall = l.surface == .floor ? -1 : l.wall, side: MoistSide? = l.surface == .face ? l.side : nil
            known.append((sidePt(l.pos, l.surface == .floor ? 0 : l.height, wall, side), l.surface == .cavity ? -2 : roomOf(l.pos, wall, side)))
            if l.surface == .face, let sd = l.side { measuredFaces.insert("\(l.wall):\(sd.rawValue)") }
        }
        let srcWalls = Set(sources.compactMap { s -> Int? in guard let l = s.loc, l.surface != .floor else { return nil }; return l.wall })
        var floorRoom: [Int: Int] = [:]
        var nx = 0
        for c in g.cells where c.surface == .floor { nx = max(nx, c.col + 1) }
        for c in g.cells where c.surface == .floor { floorRoom[c.row * nx + c.col] = c.room }
        let m = max(1, Int((0.25 / g.h).rounded()))
        let offsets = [(m, 0), (-m, 0), (0, m), (0, -m), (m, m), (-m, -m), (m, -m), (-m, m)]
        func clear(_ c: MoistGrid.Cell) -> Bool {
            offsets.allSatisfy { dx, dy in
                let col = c.col + dx
                return col >= 0 && col < nx && floorRoom[(c.row + dy) * nx + col] == c.room
            }
        }
        var best: (i: Int, d: Double, score: Double, otherSide: Bool)? = nil
        for i in 0..<g.count {
            let c = g.cells[i]
            guard provenance[i] == .estimated, w[i] >= damp * 0.5 else { continue }
            if c.surface == .cavity || (c.surface == .face && c.z > 0.6) { continue }
            if c.surface == .floor && !clear(c) { continue }
            let p = at(i), room = c.surface == .floor ? c.room : roomOf(c.pos, c.wall, c.side)
            var d = 3.0
            for k in known { d = min(d, simd_length(p - k.p) + (k.room != room && k.room >= 0 && room >= 0 ? 1 : 0)) }
            guard d >= 0.8 else { continue }
            // the unmeasured side of the wall the leak is in: the model sends water both ways, only a reading says how much
            let otherSide = c.surface == .face && srcWalls.contains(c.wall) && !measuredFaces.contains("\(c.wall):\(c.side?.rawValue ?? "")") && c.z <= 0.35
            let score = d * (w[i] < wet ? 1 : 0.75) - (c.surface == .face ? 0.05 : 0) + (otherSide ? 1.5 : 0)
            if best == nil || score > best!.score + 1e-9 { best = (i, d, score, otherSide) }
        }
        guard let b = best else { return nil }
        let c = g.cells[b.i]
        let wall = c.wall >= 0 && c.wall < input.walls.count ? input.walls[c.wall] : nil
        let roomIdx = c.surface == .face ? roomOf(c.pos, c.wall, c.side) : c.room
        let room = roomIdx >= 0 && roomIdx < input.rooms.count ? input.rooms[roomIdx] : nil
        let sideName: String = { if let r = room, !r.name.isEmpty { return "the " + r.name + " side" }; return "the other side" }()
        let far = b.d >= 3 ? "no reading within 3 m" : String(format: "the nearest reading is %.1f m away", b.d)
        let what = w[b.i] >= wet ? "it is probably wet" : w[b.i] >= damp ? "it is probably damp" : "this is about where the damp stops"
        let whereTo = c.surface == .floor ? "Take a floor reading here" : "Take a wall reading here, about \(Int((c.z * 100).rounded()) * 10) mm up"
        return MoistNextReading(surface: c.surface, pos: MoistVec(MoistNum.r3(c.pos.x), MoistNum.r3(c.pos.y)),
                                height: c.surface == .floor ? 0 : MoistNum.r3(c.z), wallId: wall?.id,
                                side: c.surface == .face ? c.side : nil, along: c.surface == .face ? MoistNum.r3(c.along) : nil,
                                roomId: room?.id, distance: MoistNum.r2(min(b.d, 3)), wetness: MoistNum.r3(w[b.i]),
                                otherSide: b.otherSide,
                                message: b.otherSide
                                    ? "\(whereTo), on \(sideName) of the wall the leak is in: the model sends the water both ways, but there is no reading on this side yet, so how much came through here is a guess."
                                    : "\(whereTo): the map thinks \(what), but \(far), so this part is a guess.")
    }
}
