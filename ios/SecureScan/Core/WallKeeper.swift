//
//  WallKeeper.swift
//  SecureScan
//
//  Adding, resizing or removing a room of a hand-made plan rebuilds its walls.
//  The rebuilt walls were numbered afresh, so a strip-out or reading marked on
//  "w3" could end up on a different wall. This keeps each wall's id where the
//  wall is still there, and moves what was marked on a wall that was split or
//  moved onto the wall now at that spot. Pure maths, unit tested.
//

import Foundation
import simd

enum WallKeeper {

    private static let near = 0.02       // on the same line
    private static let reach = 0.6       // a wall that moved

    /// The new geometry with the old walls' ids where they are the same wall.
    static func keepIDs(_ g: PlanGeometry, old: [PlanWall]) -> PlanGeometry {
        guard !old.isEmpty, !g.walls.isEmpty else { return g }
        var ids: [String: String] = [:]          // new id -> kept id
        var used = Set<String>()
        for w in g.walls {
            if let o = old.first(where: { !used.contains($0.id) && same($0, w) }) { ids[w.id] = o.id; used.insert(o.id) }
        }
        // A wall that was split (or grew): its longest piece keeps the id.
        for o in old where !used.contains(o.id) {
            let pieces = g.walls.filter { ids[$0.id] == nil }.map { ($0, overlap($0, o)) }.filter { $0.1 > 0.05 }
            if let best = pieces.max(by: { $0.1 < $1.1 }) { ids[best.0.id] = o.id; used.insert(o.id) }
        }
        var next = old.compactMap { Int($0.id.drop { !$0.isNumber }) }.max() ?? 0
        for w in g.walls where ids[w.id] == nil { next += 1; ids[w.id] = "w\(next)" }
        var out = g
        for i in out.walls.indices { out.walls[i].id = ids[out.walls[i].id] ?? out.walls[i].id }
        for i in out.openings.indices { if let id = out.openings[i].wallId { out.openings[i].wallId = ids[id] ?? id } }
        return out
    }

    /// Readings, sources and wall removals follow the spot they were marked at.
    static func follow(markup: [String: Any], old: [PlanWall], new: [PlanWall]) -> [String: Any] {
        guard !old.isEmpty else { return markup }
        let was = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = markup
        for key in ["readings", "sources"] {
            guard let list = out[key] as? [[String: Any]] else { continue }
            out[key] = list.map { item -> [String: Any] in
                guard let id = item["wallId"] as? String, let o = was[id] else { return item }
                if let n = now[id], same(o, n) { return item }
                let t = PlanDocument.number(item["wallT"]) ?? Revisit.point(item["pos"]).map { PlanBuilder.projectParam($0, o.a, o.b) } ?? 0.5
                let p = o.a + (o.b - o.a) * t
                var d = item
                guard let near = PlanBuilder.nearestWall(to: p, walls: new, maxDistance: reach) else {
                    d.removeValue(forKey: "wallId"); d.removeValue(forKey: "wallT")
                    return d
                }
                let n = new[near.index], nt = PlanBuilder.projectParam(p, n.a, n.b)
                d["wallId"] = n.id
                d["wallT"] = PlanDocument.r4(nt)
                d["pos"] = PlanDocument.pt(n.a + (n.b - n.a) * nt)
                return d
            }
        }
        if let list = out["removals"] as? [[String: Any]] {
            out["removals"] = list.flatMap { item -> [[String: Any]] in
                guard let id = item["wallId"] as? String, let o = was[id] else { return [item] }
                if let n = now[id], same(o, n) { return [item] }
                let p0 = o.a + (o.b - o.a) * (PlanDocument.number(item["t0"]) ?? 0)
                let p1 = o.a + (o.b - o.a) * (PlanDocument.number(item["t1"]) ?? 1)
                let run = PlanWall(id: "", a: p0, b: p1, height: o.height, roomIndex: 0)
                // One piece on each new wall under the marked stretch.
                let pieces = new.filter { overlap($0, run) > 0.05 }
                guard !pieces.isEmpty else { return [item] }
                let itemID = item["id"] as? String ?? "x"
                return pieces.enumerated().map { i, n in
                    var d = item
                    let a = PlanBuilder.projectParam(p0, n.a, n.b), b = PlanBuilder.projectParam(p1, n.a, n.b)
                    d["wallId"] = n.id
                    d["t0"] = PlanDocument.r4(min(a, b))
                    d["t1"] = PlanDocument.r4(max(a, b))
                    if i > 0 { d["id"] = "\(itemID)-\(i + 1)" }
                    return d
                }
            }
        }
        return out
    }

    static func same(_ a: PlanWall, _ b: PlanWall) -> Bool {
        (simd_distance(a.a, b.a) < near && simd_distance(a.b, b.b) < near)
            || (simd_distance(a.a, b.b) < near && simd_distance(a.b, b.a) < near)
    }

    /// Metres of `w` lying along `o` (0 when they are not on the same line).
    static func overlap(_ w: PlanWall, _ o: PlanWall) -> Double {
        let len = simd_distance(o.a, o.b)
        guard len > 1e-6 else { return 0 }
        let d = (o.b - o.a) / len
        for p in [w.a, w.b] where abs(cross2(d, p - o.a)) > near { return 0 }
        let s = simd_dot(w.a - o.a, d), e = simd_dot(w.b - o.a, d)
        return max(0, min(len, max(s, e)) - max(0, min(s, e)))
    }
}
