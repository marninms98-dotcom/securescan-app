//
//  ManualFloorPlan.swift
//  SecureScan
//
//  Non-LiDAR floor plan builder: room specs (name, width, length, optional
//  doors, attached edge) -> clean Contract 1 PlanGeometry with shared walls
//  split cleanly at every room corner. Foundation + simd only (unit tested).
//

import Foundation
import simd

enum ManualEdge: String, Codable, CaseIterable, Identifiable {
    case north, south, east, west
    var id: String { rawValue }
    var title: String {
        switch self {
        case .north: return "Top (North)"
        case .south: return "Bottom (South)"
        case .east: return "Right (East)"
        case .west: return "Left (West)"
        }
    }
    var shortTitle: String {
        switch self {
        case .north: return "Top"
        case .south: return "Bottom"
        case .east: return "Right"
        case .west: return "Left"
        }
    }
}

struct ManualDoorSpec: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString.lowercased()
    var edge: ManualEdge
    /// Distance along the edge from its start corner (left-to-right for north/south, top-to-bottom for east/west), in metres.
    var offsetM: Double
    var widthM: Double = 0.82
    /// "door" | "window" | "opening"
    var type: String = "door"
}

struct ManualRoomSpec: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var widthM: Double
    var lengthM: Double
    var ceilingHeightM: Double = 2.4
    /// Top-left corner in 2D plan metres (x right, y down).
    var xM: Double = 0
    var yM: Double = 0
    var doors: [ManualDoorSpec] = []

    var areaM2: Double { max(0, widthM) * max(0, lengthM) }
    var maxX: Double { xM + max(0.3, widthM) }
    var maxY: Double { yM + max(0.3, lengthM) }
}

struct ManualRoomsFile: Codable, Equatable {
    var version: Int = 1
    var rooms: [ManualRoomSpec]
}

enum ManualFloorPlan {
    static let roomPresets: [String] = [
        "Laundry", "Ensuite", "Bathroom", "Bedroom", "Hallway",
        "Kitchen", "Lounge", "Dining", "Garage", "Study",
    ]

    /// Computes a clean snapped top-left origin for a new room attached to `edge` of `existing`.
    static func attachedOrigin(to existing: ManualRoomSpec, edge: ManualEdge, width: Double, length: Double) -> (x: Double, y: Double) {
        let w = max(0.3, width)
        let l = max(0.3, length)
        switch edge {
        case .east:
            return (roundMM(existing.maxX), roundMM(existing.yM))
        case .west:
            return (roundMM(existing.xM - w), roundMM(existing.yM))
        case .south:
            return (roundMM(existing.xM), roundMM(existing.maxY))
        case .north:
            return (roundMM(existing.xM), roundMM(existing.yM - l))
        }
    }

    private static func roundMM(_ x: Double) -> Double {
        (x * 1000).rounded() / 1000
    }

    private struct RawEdge {
        var isHorizontal: Bool
        var coord: Double          // y if horizontal, x if vertical
        var start: Double          // min x if horizontal, min y if vertical
        var end: Double            // max x if horizontal, max y if vertical
        var height: Double
        var roomIndex: Int
        var roomID: String
        var edge: ManualEdge
    }

    private struct WallKey: Hashable {
        var isHorizontal: Bool
        var coordMM: Int
        var startMM: Int
        var endMM: Int
    }

    /// Converts manual room rectangles into a Contract 1 `PlanGeometry`.
    /// Shared walls between adjacent rooms are split at every room corner and deduplicated,
    /// so highlighting any room's wall segment never bleeds into a neighbouring room.
    static func buildGeometry(rooms inputRooms: [ManualRoomSpec]) -> PlanGeometry {
        let valid = inputRooms.filter { $0.widthM >= 0.3 && $0.lengthM >= 0.3 }
        guard !valid.isEmpty else { return PlanGeometry() }

        let minX = valid.map(\.xM).min() ?? 0
        let minY = valid.map(\.yM).min() ?? 0

        let rooms: [ManualRoomSpec] = valid.map { r in
            var copy = r
            copy.xM = roundMM(r.xM - minX)
            copy.yM = roundMM(r.yM - minY)
            copy.widthM = roundMM(r.widthM)
            copy.lengthM = roundMM(r.lengthM)
            copy.ceilingHeightM = max(1.8, roundMM(r.ceilingHeightM))
            return copy
        }

        // 1. Collect all room boundary edges and split coordinates along every shared axis.
        var rawEdges: [RawEdge] = []
        var hSplitsByY: [Int: Set<Int>] = [:]
        var vSplitsByX: [Int: Set<Int>] = [:]

        for (idx, r) in rooms.enumerated() {
            let x0 = r.xM, x1 = roundMM(r.xM + r.widthM)
            let y0 = r.yM, y1 = roundMM(r.yM + r.lengthM)
            let h = r.ceilingHeightM
            let x0mm = mm(x0), x1mm = mm(x1), y0mm = mm(y0), y1mm = mm(y1)

            rawEdges.append(RawEdge(isHorizontal: true, coord: y0, start: x0, end: x1, height: h, roomIndex: idx, roomID: r.id, edge: .north))
            rawEdges.append(RawEdge(isHorizontal: true, coord: y1, start: x0, end: x1, height: h, roomIndex: idx, roomID: r.id, edge: .south))
            rawEdges.append(RawEdge(isHorizontal: false, coord: x0, start: y0, end: y1, height: h, roomIndex: idx, roomID: r.id, edge: .west))
            rawEdges.append(RawEdge(isHorizontal: false, coord: x1, start: y0, end: y1, height: h, roomIndex: idx, roomID: r.id, edge: .east))

            hSplitsByY[y0mm, default: []].insert(x0mm)
            hSplitsByY[y0mm, default: []].insert(x1mm)
            hSplitsByY[y1mm, default: []].insert(x0mm)
            hSplitsByY[y1mm, default: []].insert(x1mm)

            vSplitsByX[x0mm, default: []].insert(y0mm)
            vSplitsByX[x0mm, default: []].insert(y1mm)
            vSplitsByX[x1mm, default: []].insert(y0mm)
            vSplitsByX[x1mm, default: []].insert(y1mm)
        }

        // 2. Split every raw edge at all vertices lying strictly between its endpoints, then deduplicate.
        var seen: [WallKey: PlanWall] = [:]
        var orderedKeys: [WallKey] = []

        for e in rawEdges {
            let cMM = mm(e.coord)
            let sMM = mm(e.start)
            let endMM = mm(e.end)
            let splits = (e.isHorizontal ? hSplitsByY[cMM] : vSplitsByX[cMM]) ?? []
            let pts = splits.filter { $0 >= sMM && $0 <= endMM }.sorted()
            guard pts.count >= 2 else { continue }
            for i in 0..<(pts.count - 1) {
                let aMM = pts[i], bMM = pts[i + 1]
                guard bMM - aMM >= 50 else { continue } // ignore <50 mm slivers
                let key = WallKey(isHorizontal: e.isHorizontal, coordMM: cMM, startMM: aMM, endMM: bMM)
                if var existing = seen[key] {
                    if e.height > existing.height { existing.height = e.height; seen[key] = existing }
                } else {
                    let aCoord = Double(aMM) / 1000.0
                    let bCoord = Double(bMM) / 1000.0
                    let cCoord = Double(cMM) / 1000.0
                    let a = e.isHorizontal ? PlanVec(aCoord, cCoord) : PlanVec(cCoord, aCoord)
                    let b = e.isHorizontal ? PlanVec(bCoord, cCoord) : PlanVec(cCoord, bCoord)
                    let wall = PlanWall(id: "w\(orderedKeys.count + 1)", a: a, b: b, height: e.height, roomIndex: e.roomIndex)
                    seen[key] = wall
                    orderedKeys.append(key)
                }
            }
        }

        let walls: [PlanWall] = orderedKeys.compactMap { seen[$0] }

        // 3. Build PlanRoom entries.
        let planRooms: [PlanRoom] = rooms.enumerated().map { idx, r in
            let x0 = r.xM, x1 = roundMM(r.xM + r.widthM)
            let y0 = r.yM, y1 = roundMM(r.yM + r.lengthM)
            let poly: [PlanVec] = [
                PlanVec(x0, y0),
                PlanVec(x1, y0),
                PlanVec(x1, y1),
                PlanVec(x0, y1),
            ]
            let rid = r.id.hasPrefix("r") ? r.id : "r\(idx + 1)"
            return PlanRoom(id: rid, name: r.name.isEmpty ? "Room \(idx + 1)" : r.name, polygon: poly, area: r.areaM2)
        }

        // 4. Map doors/windows/openings onto matching split wall segments.
        var openings: [PlanOpening] = []
        for r in rooms {
            let x0 = r.xM, x1 = roundMM(r.xM + r.widthM)
            let y0 = r.yM, y1 = roundMM(r.yM + r.lengthM)
            for door in r.doors {
                let isH = (door.edge == .north || door.edge == .south)
                let edgeStart = isH ? x0 : y0
                let edgeEnd = isH ? x1 : y1
                let edgeLen = edgeEnd - edgeStart
                let w = min(max(0.4, door.widthM), max(0.4, edgeLen - 0.1))
                let clampedOffset = min(max(0.05, door.offsetM), max(0.05, edgeLen - w - 0.05))
                let s0 = roundMM(edgeStart + clampedOffset)
                let s1 = roundMM(s0 + w)
                let mid = (s0 + s1) / 2.0
                let coord: Double
                switch door.edge {
                case .north: coord = y0
                case .south: coord = y1
                case .west: coord = x0
                case .east: coord = x1
                }
                let a = isH ? PlanVec(s0, coord) : PlanVec(coord, s0)
                let b = isH ? PlanVec(s1, coord) : PlanVec(coord, s1)
                let wallId = walls.first { wall in
                    let wallH = abs(wall.a.y - wall.b.y) < 0.02
                    guard wallH == isH else { return false }
                    let wCoord = wallH ? wall.a.y : wall.a.x
                    guard abs(wCoord - coord) < 0.02 else { return false }
                    let wMin = min(wallH ? wall.a.x : wall.a.y, wallH ? wall.b.x : wall.b.y)
                    let wMax = max(wallH ? wall.a.x : wall.a.y, wallH ? wall.b.x : wall.b.y)
                    return mid >= wMin - 0.02 && mid <= wMax + 0.02
                }?.id
                let isWindow = door.type == "window"
                openings.append(PlanOpening(
                    id: "o\(openings.count + 1)",
                    type: door.type,
                    wallId: wallId,
                    a: a,
                    b: b,
                    height: isWindow ? 1.2 : 2.04,
                    sill: isWindow ? 0.9 : 0
                ))
            }
        }

        return PlanGeometry(walls: walls, openings: openings, rooms: planRooms, objects: [])
    }

    /// Builds or merges a manual plan document, preserving all existing markup (notes, readings, photos, removals, equipment).
    /// When a room added to the North or West shifts the normalized (minX, minY) origin, translates existing markup
    /// coordinates by the same delta so previously logged photos, readings, sources and equipment stay in their rooms.
    static func buildDocument(existing: [String: Any]?,
                              id: String,
                              address: String,
                              jobRef: String,
                              createdAt: Date,
                              now: Date,
                              rooms: [ManualRoomSpec]) -> (doc: [String: Any], geometry: PlanGeometry) {
        // A LiDAR-scanned plan is never replaced by an empty hand-made one: opening the walk-through
        // on a scanned job (to add photos or a voice note) used to wipe its walls and rooms.
        if let existing, rooms.isEmpty, isScanned(existing) {
            var doc = existing
            doc["updatedAt"] = PlanDocument.iso(now)
            if !address.isEmpty { doc["address"] = address }
            if !jobRef.isEmpty { doc["jobRef"] = jobRef }
            return (doc, scannedGeometry(existing))
        }
        var g = buildGeometry(rooms: rooms)
        var doc: [String: Any]
        if let existing, !existing.isEmpty {
            let delta = originShift(existing: existing, newRooms: g.rooms)
            var shifted = delta.map { shiftMarkup(existing, by: $0) } ?? existing
            // The same wall keeps its id, and what was marked on a wall stays at its spot.
            let d = delta ?? PlanVec(0, 0)
            let oldWalls = Revisit.walls(existing).map { PlanWall(id: $0.id, a: $0.a + d, b: $0.b + d, height: $0.height, roomIndex: 0) }
            g = WallKeeper.keepIDs(g, old: oldWalls)
            if let markup = shifted["markup"] as? [String: Any] {
                shifted["markup"] = WallKeeper.follow(markup: markup, old: oldWalls, new: g.walls)
            }
            doc = PlanDocument.merged(existing: shifted, geometry: g)
            // Names typed here win: this screen owns the rooms of a hand-made plan.
            doc["rooms"] = g.rooms.map { PlanDocument.roomJSON($0, name: $0.name) }
            doc["updatedAt"] = PlanDocument.iso(now)
            if !address.isEmpty { doc["address"] = address }
            if !jobRef.isEmpty { doc["jobRef"] = jobRef }
        } else {
            doc = PlanDocument.newDocument(id: id, address: address, jobRef: jobRef,
                                           createdAt: createdAt, now: now, geometry: g)
        }
        // Mark honestly that geometry was entered manually (no LiDAR 3D scan).
        doc["scanSource"] = "manual"
        var markup = (doc["markup"] as? [String: Any]) ?? [:]
        var report = (markup["report"] as? [String: Any]) ?? [:]
        report["approximate"] = true
        var include = (report["include"] as? [String: Any]) ?? [:]
        if include["isometric"] == nil { include["isometric"] = false }
        if include["roomPages"] == nil { include["roomPages"] = false }
        report["include"] = include
        markup["report"] = report
        doc["markup"] = markup
        return (WalkthroughLog.rehome(doc), g)
    }

    /// The rooms tapped as wet, as indicative affected areas (rewritten each time; others are kept).
    static func withAffected(_ doc: [String: Any], rooms: [ManualRoomSpec], affected: Set<String>) -> [String: Any] {
        var out = doc
        var markup = (out["markup"] as? [String: Any]) ?? [:]
        var list = ((markup["affected"] as? [[String: Any]]) ?? []).filter { !(($0["id"] as? String) ?? "").hasPrefix("wt-room-") }
        if let minX = rooms.map(\.xM).min(), let minY = rooms.map(\.yM).min() {
            for r in rooms where affected.contains(r.id) {
                let x0 = PlanDocument.r3(r.xM - minX), y0 = PlanDocument.r3(r.yM - minY)
                let x1 = PlanDocument.r3(x0 + r.widthM), y1 = PlanDocument.r3(y0 + r.lengthM)
                list.append([
                    "id": "wt-room-\(r.id)",
                    "label": "\(r.name) · affected",
                    "polygon": [[x0, y0], [x1, y0], [x1, y1], [x0, y1]],
                    "indicative": true,
                    "method": "room",
                    "visit": "v1",
                    "source": "manual",
                ])
            }
        }
        markup["affected"] = list
        out["markup"] = markup
        return out
    }

    /// The plan came from the LiDAR scan (or anything but this builder).
    static func isScanned(_ doc: [String: Any]) -> Bool {
        (doc["scanSource"] as? String) != "manual" && !((doc["walls"] as? [Any]) ?? []).isEmpty
    }

    private static func scannedGeometry(_ doc: [String: Any]) -> PlanGeometry {
        let rooms = (doc["rooms"] as? [[String: Any]] ?? []).enumerated().map { i, r in
            PlanRoom(id: r["id"] as? String ?? "r\(i + 1)", name: r["name"] as? String ?? "",
                     polygon: (r["polygon"] as? [Any] ?? []).compactMap { Revisit.point($0) }, area: PlanDocument.number(r["area"]) ?? 0)
        }
        return PlanGeometry(walls: Revisit.walls(doc), openings: [], rooms: rooms, objects: [])
    }

    /// How far a room added to the north or west moved the plan's origin; nil when it didn't move.
    private static func originShift(existing: [String: Any], newRooms: [PlanRoom]) -> PlanVec? {
        guard let oldRooms = existing["rooms"] as? [[String: Any]], !oldRooms.isEmpty, !newRooms.isEmpty else { return nil }
        var delta: PlanVec?
        for nr in newRooms {
            guard let n0 = nr.polygon.first,
                  let match = oldRooms.first(where: { ($0["id"] as? String) == nr.id }),
                  let poly = match["polygon"] as? [Any],
                  let o0 = Revisit.point(poly.first) else { continue }
            delta = PlanVec(roundMM(n0.x - o0.x), roundMM(n0.y - o0.y))
            break
        }
        guard let d = delta, abs(d.x) > 0.001 || abs(d.y) > 0.001 else { return nil }
        return d
    }

    private static func shiftMarkup(_ existing: [String: Any], by d: PlanVec) -> [String: Any] {
        var out = existing
        guard var markup = out["markup"] as? [String: Any] else { return out }

        func shiftPt(_ any: Any?) -> Any? {
            guard let p = Revisit.point(any) else { return any }
            return PlanDocument.pt(PlanVec(p.x + d.x, p.y + d.y))
        }
        func shiftPoly(_ any: Any?) -> Any? {
            guard let arr = any as? [Any] else { return any }
            return arr.compactMap { p -> [Double]? in
                guard let v = Revisit.point(p) else { return nil }
                return PlanDocument.pt(PlanVec(v.x + d.x, v.y + d.y))
            }
        }
        func shiftItems(_ key: String) {
            guard let items = markup[key] as? [[String: Any]] else { return }
            markup[key] = items.map { item -> [String: Any] in
                var c = item
                if c["pos"] != nil { c["pos"] = shiftPt(c["pos"]) }
                if c["cam"] != nil { c["cam"] = shiftPt(c["cam"]) }
                if c["polygon"] != nil { c["polygon"] = shiftPoly(c["polygon"]) }
                if c["area"] != nil { c["area"] = shiftPoly(c["area"]) }
                return c
            }
        }
        for key in ["readings", "sources", "equipment", "affected", "removals", "floors"] {
            shiftItems(key)
        }
        if var mm = markup["moistureModel"] as? [String: Any],
           let tweaks = mm["tweaks"] as? [[String: Any]] {
            mm["tweaks"] = tweaks.map { t -> [String: Any] in
                var c = t
                // Only shift plan-space floor/barrier/outline tweaks (wall face tweaks are [along, height]).
                let kind = (c["kind"] as? String) ?? ""
                let surf = (c["surface"] as? String) ?? ""
                if kind == "barrier" || kind == "floorOutline" || (kind == "brush" && surf == "floor") {
                    if c["points"] != nil { c["points"] = shiftPoly(c["points"]) }
                }
                return c
            }
            markup["moistureModel"] = mm
        }
        out["markup"] = markup
        return out
    }

    private static func mm(_ x: Double) -> Int {
        Int((x * 1000.0).rounded())
    }
}
