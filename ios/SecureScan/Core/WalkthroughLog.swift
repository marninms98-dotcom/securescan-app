//
//  WalkthroughLog.swift
//  SecureScan
//
//  The photos and meter readings of a site walk-through (no LiDAR needed), as
//  items of plan.json. Pure functions over the document so every write goes
//  through one place and can be unit tested:
//    * a photo is kept the moment it is taken; a meter photo whose number has
//      not been typed yet stays a photo with `needsValue: true`, so nothing is
//      lost and nothing without a number is ever counted as a reading;
//    * the room is kept by name, so a photo taken before the room is on the
//      plan moves into the room when the room is added;
//    * `place` pins an item where it was taken, snapped to the nearest wall.
//  Foundation + simd only.
//

import Foundation
import simd

enum WalkthroughPhotoTag: String, CaseIterable, Identifiable {
    case reading = "Meter reading"
    case overview = "Overview"
    case source = "Water source"
    case damage = "Damage / strip-out"
    case builderPlan = "Builder floor plan"

    var id: String { rawValue }

    /// `tag` in plan.json.
    var key: String {
        switch self {
        case .reading: return "meter"
        case .overview: return "overview"
        case .source: return "source"
        case .damage: return "damage"
        case .builderPlan: return "builderPlan"
        }
    }

    init?(key: String?) {
        guard let t = Self.allCases.first(where: { $0.key == key }) else { return nil }
        self = t
    }

    /// The camera's mode strip and the chips.
    var short: String {
        switch self {
        case .reading: return "Meter"
        case .overview: return "Photo"
        case .source: return "Source"
        case .damage: return "Damage"
        case .builderPlan: return "Plan"
        }
    }

    /// The caption a photo gets when nothing was typed.
    var caption: String {
        switch self {
        case .reading: return "Meter photo, number not entered yet"
        case .overview: return "Overview"
        case .source: return "Water source"
        case .damage: return "Damage"
        case .builderPlan: return "Builder floor plan"
        }
    }
}

struct WalkthroughEntry: Identifiable, Equatable {
    var id: String
    var tag: WalkthroughPhotoTag
    var room: String = ""
    var value: Double? = nil
    var material: String = "wall"
    var heightM: Double? = nil
    var reference: Bool = false
    /// Leak cause of a water source ("Shower", "Roof"...).
    var cause: String = ""
    /// A water source that is certain, not suspected.
    var confirmed: Bool = false
    /// Only what the person typed.
    var note: String = ""
    var file: String = ""
    var takenAt: String = ""
    /// The number shown on the plan (readings and photos are numbered apart).
    var n: Int? = nil
    /// Pinned to a spot on the plan (by hand here or in the editor, or by the AR camera).
    var placed: Bool = false
    /// Made by the walk-through, so it can be changed here (AR items have their own screens).
    var editable: Bool = true

    var needsNumber: Bool { tag == .reading && value == nil }
    /// Things that belong at a spot in a room (a builder's drawing does not).
    var canPlace: Bool { tag != .builderPlan }
}

enum WalkthroughLog {

    /// How far from a wall a tap still means "on that wall".
    static let wallReach = 0.6

    // MARK: Read

    /// Everything with a photo or a value, oldest first.
    static func entries(_ doc: [String: Any]) -> [WalkthroughEntry] {
        let markup = doc["markup"] as? [String: Any] ?? [:]
        var out: [WalkthroughEntry] = []
        for s in markup["sources"] as? [[String: Any]] ?? [] {
            if var e = entry(s) { e.tag = .source; out.append(e) }
        }
        for r in markup["readings"] as? [[String: Any]] ?? [] {
            guard (r["kind"] as? String) != "boundary" else { continue }
            if let e = entry(r) { out.append(e) }
        }
        return out.enumerated().sorted { a, b in
            a.element.takenAt == b.element.takenAt ? a.offset < b.offset : a.element.takenAt < b.element.takenAt
        }.map(\.element)
    }

    private static func entry(_ d: [String: Any]) -> WalkthroughEntry? {
        guard let id = d["id"] as? String else { return nil }
        let known = WalkthroughPhotoTag(key: d["tag"] as? String)
        let isReading = (d["kind"] as? String ?? "reading") == "reading"
        var e = WalkthroughEntry(id: id, tag: known ?? (isReading ? .reading : .overview))
        e.room = d["room"] as? String ?? ""
        e.value = PlanDocument.number(d["value"])
        e.material = d["material"] as? String ?? "wall"
        e.heightM = PlanDocument.number(d["height"])
        e.reference = d["reference"] as? Bool ?? false
        e.cause = d["cause"] as? String ?? ""
        e.confirmed = (d["status"] as? String) == "confirmed"
        // Items made by this screen keep the typed words apart from the caption (a caption changed
        // elsewhere in the app counts as typed).
        let shown = d["note"] as? String ?? ""
        if let known {
            let typed = d["userNote"] as? String ?? ""
            e.note = shown.isEmpty || shown == known.caption ? typed : shown
        } else {
            e.note = shown.isEmpty ? (d["label"] as? String ?? "") : shown
        }
        e.file = d["photoFile"] as? String ?? "photos/\(id).jpg"
        e.takenAt = d["takenAt"] as? String ?? ""
        e.n = PlanDocument.number(d["n"]).map { Int($0) }
        e.placed = (d["placed"] as? Bool ?? false) || d["wallId"] is String || (d["source"] as? String) == "ar"
        e.editable = known != nil || ((d["source"] as? String) == "manual" && d["photoFile"] is String)
        return e
    }

    static func missingNumbers(_ doc: [String: Any]) -> Int { entries(doc).filter(\.needsNumber).count }

    static func unplaced(_ doc: [String: Any]) -> [WalkthroughEntry] {
        entries(doc).filter { $0.editable && $0.canPlace && !$0.placed }
    }

    // MARK: Write

    /// Adds the entry, or rewrites the item with its id. Keys this screen does not know are kept.
    static func put(_ e: WalkthroughEntry, photo: String? = nil, into doc: [String: Any]) -> [String: Any] {
        var out = doc
        var markup = out["markup"] as? [String: Any] ?? [:]
        var readings = markup["readings"] as? [[String: Any]] ?? []
        var sources = markup["sources"] as? [[String: Any]] ?? []
        let ri = readings.firstIndex { ($0["id"] as? String) == e.id }
        let si = sources.firstIndex { ($0["id"] as? String) == e.id }
        var d: [String: Any] = ["id": e.id, "source": "manual", "visit": PlanDocument.currentVisit(markup),
                                "takenAt": e.takenAt, "pos": [0.5, 0.5]]
        if let ri { d = readings[ri] } else if let si { d = sources[si] }
        let note = e.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let photo { d["photo"] = photo }
        d["photoFile"] = e.file
        d["tag"] = e.tag.key
        d["room"] = e.room
        set(&d, "userNote", note.isEmpty ? nil : note)
        if let h = e.heightM { d["height"] = PlanDocument.r3(h) } else { d.removeValue(forKey: "height") }

        if e.tag == .source {
            for k in ["kind", "n", "value", "needsValue", "material", "reference", "note"] { d.removeValue(forKey: k) }
            set(&d, "cause", e.cause.isEmpty ? nil : e.cause)
            let cause = e.cause.isEmpty ? "Water source" : (e.cause == "Unknown" ? "Water source, cause unknown" : e.cause)
            d["label"] = note.isEmpty ? cause : "\(cause) · \(note)"
            d["status"] = e.confirmed ? "confirmed" : "suspected"
            if d["type"] == nil { d["type"] = "unknown" }
            if let ri { readings.remove(at: ri) }
            if let si { sources[si] = d } else { sources.append(d) }
        } else {
            for k in ["label", "cause", "status", "type"] { d.removeValue(forKey: k) }
            let isReading = e.tag == .reading && e.value != nil
            let kind = isReading ? "reading" : "photo"
            if (d["kind"] as? String) != kind || PlanDocument.number(d["n"]) == nil {
                d["n"] = nextNumber(readings, kind: kind, except: e.id)
            }
            d["kind"] = kind
            d["material"] = e.material
            d["reference"] = isReading && e.reference
            d["note"] = note.isEmpty ? (isReading ? "" : e.tag.caption) : note
            set(&d, "value", isReading ? e.value : nil)
            set(&d, "needsValue", e.needsNumber ? true : nil)
            // A reading measured on several visits: the latest entry mirrors the top-level value.
            if isReading, var h = d["history"] as? [[String: Any]], !h.isEmpty, let v = e.value {
                h[h.count - 1]["value"] = v
                d["history"] = h
            }
            if let si { sources.remove(at: si) }
            if let ri { readings[ri] = d } else { readings.append(d) }
        }
        markup["readings"] = readings
        markup["sources"] = sources
        out["markup"] = markup
        return rehome(out)
    }

    private static func set(_ d: inout [String: Any], _ key: String, _ value: Any?) {
        if let value { d[key] = value } else { d.removeValue(forKey: key) }
    }

    /// Readings and photos have separate number sequences (as in the plan editor).
    static func nextNumber(_ readings: [[String: Any]], kind: String, except id: String) -> Int {
        (readings.filter { ($0["kind"] as? String ?? "reading") == kind && ($0["id"] as? String) != id }
            .compactMap { PlanDocument.number($0["n"]) }.map { Int($0) }.max() ?? 0) + 1
    }

    static func remove(_ id: String, from doc: [String: Any]) -> [String: Any] {
        var out = doc
        var markup = out["markup"] as? [String: Any] ?? [:]
        for key in ["readings", "sources"] {
            guard var list = markup[key] as? [[String: Any]] else { continue }
            list.removeAll { ($0["id"] as? String) == id }
            markup[key] = list
        }
        out["markup"] = markup
        return out
    }

    // MARK: Where it is

    /// Items not pinned by hand go into their room by name (spread out, so the pins don't stack).
    /// Run after every change of the rooms: a photo taken before its room existed moves in then.
    static func rehome(_ doc: [String: Any]) -> [String: Any] {
        var rooms: [String: [PlanVec]] = [:]
        for r in doc["rooms"] as? [[String: Any]] ?? [] {
            let name = roomKey(r["name"] as? String ?? "")
            let poly = (r["polygon"] as? [Any] ?? []).compactMap { Revisit.point($0) }
            if !name.isEmpty, poly.count >= 3, rooms[name] == nil { rooms[name] = poly }
        }
        guard !rooms.isEmpty else { return doc }
        var out = doc
        var markup = out["markup"] as? [String: Any] ?? [:]
        var seen: [String: Int] = [:]
        for key in ["sources", "readings"] {
            guard let list = markup[key] as? [[String: Any]] else { continue }
            markup[key] = list.map { item -> [String: Any] in
                guard item["tag"] is String, (item["placed"] as? Bool) != true, !(item["wallId"] is String) else { return item }
                let name = roomKey(item["room"] as? String ?? "")
                guard let poly = rooms[name] else { return item }
                let i = seen[name, default: 0]
                seen[name] = i + 1
                var d = item
                d["pos"] = PlanDocument.pt(spot(in: poly, index: i))
                return d
            }
        }
        out["markup"] = markup
        return out
    }

    private static func roomKey(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The room's middle, then a widening spiral round it.
    static func spot(in poly: [PlanVec], index i: Int) -> PlanVec {
        let xs = poly.map(\.x), ys = poly.map(\.y)
        let c = PlanVec((xs.min()! + xs.max()!) / 2, (ys.min()! + ys.max()!) / 2)
        let room = 0.35 * min(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
        guard i > 0 else { return c }
        let r = min(0.28 * Double(i).squareRoot(), room), a = Double(i) * 2.399963
        let p = c + PlanVec(cos(a), sin(a)) * r
        return FloorArea.inside(p, poly) ? p : c
    }

    struct Pin: Equatable {
        var pos: PlanVec
        var wallId: String?
        var wallT: Double?
        /// +1 / -1: the side of the wall the tap was on (as the plan editor writes it).
        var side: Int?
    }

    /// Where a tap on the plan pins an item: on the nearest wall in reach, else that floor spot.
    static func pin(at p: PlanVec, walls: [PlanWall], onWall: Bool) -> Pin {
        guard onWall, let near = PlanBuilder.nearestWall(to: p, walls: walls, maxDistance: wallReach) else {
            return Pin(pos: p, wallId: nil, wallT: nil, side: nil)
        }
        let w = walls[near.index]
        let t = PlanBuilder.projectParam(p, w.a, w.b)
        return Pin(pos: w.a + (w.b - w.a) * t, wallId: w.id, wallT: t, side: cross2(w.b - w.a, p - w.a) >= 0 ? 1 : -1)
    }

    static func place(_ id: String, at p: PlanVec, in doc: [String: Any]) -> [String: Any] {
        let walls = Revisit.walls(doc)
        let roomName = (doc["rooms"] as? [[String: Any]] ?? []).first { r in
            FloorArea.inside(p, (r["polygon"] as? [Any] ?? []).compactMap { Revisit.point($0) })
        }?["name"] as? String
        return change(id, in: doc) { d in
            let onWall = (d["kind"] as? String) != "reading" || !["floor", "ceiling"].contains(d["material"] as? String ?? "wall")
            let pin = Self.pin(at: p, walls: walls, onWall: onWall)
            d["pos"] = PlanDocument.pt(pin.pos)
            d["placed"] = true
            set(&d, "wallId", pin.wallId)
            set(&d, "wallT", pin.wallT.map { PlanDocument.r4($0) })
            set(&d, "side", pin.side)
            if let roomName { d["room"] = roomName }
        }
    }

    private static func change(_ id: String, in doc: [String: Any], _ body: (inout [String: Any]) -> Void) -> [String: Any] {
        var out = doc
        var markup = out["markup"] as? [String: Any] ?? [:]
        for key in ["readings", "sources"] {
            guard var list = markup[key] as? [[String: Any]], let i = list.firstIndex(where: { ($0["id"] as? String) == id }) else { continue }
            body(&list[i])
            markup[key] = list
        }
        out["markup"] = markup
        return out
    }
}

/// The number typed off the meter.
enum MeterNumber {
    static func key(_ k: String, on text: String) -> String {
        switch k {
        case "⌫": return String(text.dropLast())
        case ".": return text.contains(".") ? text : (text.isEmpty ? "0." : text + ".")
        default:
            let t = text == "0" ? k : text + k
            guard let v = Double(t), v <= 100, t.count <= 5 else { return text }
            return t
        }
    }
    static func value(_ text: String) -> Double? {
        guard let v = Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)), v.isFinite, v >= 0, v <= 100 else { return nil }
        return v
    }
}

/// Rough heights up the wall: said as "about" in the report.
enum RoughHeight {
    static let mm = [100, 300, 600, 900, 1200, 1500, 1800, 2100]
    static var labels: [String] { mm.map { "\($0) mm" } }
    static func metres(_ label: String) -> Double? { Double(label.replacingOccurrences(of: " mm", with: "")).map { $0 / 1000 } }
    static func label(_ m: Double?) -> String { m.map { "\(Int(($0 * 1000).rounded())) mm" } ?? "" }
}
