//
//  WalkthroughTests.swift
//  SecureScanTests
//
//  The site walk-through: photos kept without a number, moved into rooms added
//  later, pinned to walls; a scanned plan never wiped; marks staying on their
//  wall when rooms are added; the finish check and "has it really arrived".
//

import XCTest
import simd

final class WalkthroughTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 2000)
    private let bath = ManualRoomSpec(id: "r1", name: "Bathroom", widthM: 2.4, lengthM: 2.0)

    private func build(_ existing: [String: Any]?, _ rooms: [ManualRoomSpec]) -> [String: Any] {
        ManualFloorPlan.buildDocument(existing: existing, id: "job", address: "12 Sample Rd", jobRef: "REF", createdAt: now, now: now, rooms: rooms).doc
    }
    private func items(_ doc: [String: Any], _ key: String) -> [[String: Any]] {
        ((doc["markup"] as? [String: Any])?[key] as? [[String: Any]]) ?? []
    }
    private func item(_ doc: [String: Any], _ id: String) -> [String: Any] {
        (items(doc, "readings") + items(doc, "sources")).first { ($0["id"] as? String) == id } ?? [:]
    }
    private func meter(_ id: String, _ value: Double?, room: String = "") -> WalkthroughEntry {
        WalkthroughEntry(id: id, tag: .reading, room: room, value: value, file: "photos/\(id).jpg", takenAt: "2026-12-04T01:0\(id.count):00Z")
    }

    // MARK: Nothing is lost

    /// Opening the walk-through on a scanned job (to add a photo or a voice note) used to replace
    /// its walls and rooms with an empty hand-made plan.
    func testScannedPlanSurvivesAWalkthroughWithNoRooms() {
        var scanned = PlanDocument.newDocument(id: "job", address: "", jobRef: "", createdAt: now, now: now,
                                               geometry: PlanBuilder.build(rooms: SimulatedScan.rooms(), readings: []))
        scanned["updatedAt"] = "x"
        let walls = (scanned["walls"] as? [Any])?.count ?? 0, rooms = (scanned["rooms"] as? [Any])?.count ?? 0
        XCTAssertGreaterThan(walls, 4)
        let out = build(scanned, [])
        XCTAssertEqual((out["walls"] as? [Any])?.count, walls)
        XCTAssertEqual((out["rooms"] as? [Any])?.count, rooms)
        XCTAssertNil(out["scanSource"])
        XCTAssertEqual(out["address"] as? String, "12 Sample Rd")
    }

    /// 0 and 1 read back from a file also answer to Bool; taking them for one lost every wall along the
    /// plan's top and left edges on return visits and in the moisture picture.
    func testAPlanReadBackFromItsFileKeepsEveryWallAndCorner() throws {
        let doc = build(nil, [bath])
        let data = try PlanDocument.data(doc)
        let back = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Revisit.walls(back).count, 4)
        XCTAssertEqual(Revisit.rooms(back).map(\.count), [4])
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data("[0, 1, 0.5, true, false, null]".utf8)) as? [Any])
        XCTAssertEqual(raw.map { PlanDocument.number($0) }, [0, 1, 0.5, nil, nil, nil])
        XCTAssertEqual(PlanDocument.number(0), 0)
        XCTAssertEqual(PlanDocument.number(1.0), 1)
        XCTAssertNil(PlanDocument.number(true))
        XCTAssertNil(PlanDocument.number(Double.nan))
    }

    func testMeterPhotoWithoutANumberIsKeptAndNeverCountsAsAReading() {
        var doc = WalkthroughLog.put(meter("a", nil), photo: "photos/a.jpg", into: build(nil, []))
        XCTAssertEqual(item(doc, "a")["kind"] as? String, "photo")
        XCTAssertEqual(item(doc, "a")["needsValue"] as? Bool, true)
        XCTAssertNil(item(doc, "a")["value"])
        XCTAssertEqual(WalkthroughLog.missingNumbers(doc), 1)

        var e = WalkthroughLog.entries(doc)[0]
        XCTAssertEqual(e.note, "")
        e.value = 42
        e.heightM = 0.3
        doc = WalkthroughLog.put(e, into: doc)
        XCTAssertEqual(item(doc, "a")["kind"] as? String, "reading")
        XCTAssertEqual(item(doc, "a")["value"] as? Double, 42)
        XCTAssertEqual(item(doc, "a")["height"] as? Double, 0.3)
        XCTAssertNil(item(doc, "a")["needsValue"])
        XCTAssertEqual(item(doc, "a")["photo"] as? String, "photos/a.jpg")
        XCTAssertEqual(items(doc, "readings").count, 1)
        XCTAssertEqual(WalkthroughLog.missingNumbers(doc), 0)
    }

    func testReadingsAndPhotosAreNumberedApart() {
        var doc = build(nil, [])
        doc = WalkthroughLog.put(WalkthroughEntry(id: "p1", tag: .overview), into: doc)
        doc = WalkthroughLog.put(WalkthroughEntry(id: "p2", tag: .damage), into: doc)
        doc = WalkthroughLog.put(meter("r1", 30), into: doc)
        XCTAssertEqual(item(doc, "p2")["n"] as? Int, 2)
        XCTAssertEqual(item(doc, "r1")["n"] as? Int, 1)
        XCTAssertEqual(item(doc, "p2")["note"] as? String, "Damage")
    }

    func testAPhotoCanBecomeTheSourceAndBack() {
        var doc = WalkthroughLog.put(WalkthroughEntry(id: "p1", tag: .overview, note: "under sink"), photo: "x", into: build(nil, []))
        var e = WalkthroughLog.entries(doc)[0]
        e.tag = .source
        e.cause = "Flexi hose"
        e.confirmed = true
        doc = WalkthroughLog.put(e, into: doc)
        XCTAssertTrue(items(doc, "readings").isEmpty)
        XCTAssertEqual(item(doc, "p1")["label"] as? String, "Flexi hose · under sink")
        XCTAssertEqual(item(doc, "p1")["status"] as? String, "confirmed")
        XCTAssertEqual(item(doc, "p1")["photo"] as? String, "x")
        e = WalkthroughLog.entries(doc)[0]
        XCTAssertEqual(e.note, "under sink")
        e.tag = .damage
        doc = WalkthroughLog.put(e, into: doc)
        XCTAssertTrue(items(doc, "sources").isEmpty)
        XCTAssertEqual(item(doc, "p1")["note"] as? String, "under sink")
    }

    func testAnOlderCopyKeepsTheSentStampAndNewVoiceNotes() {
        let disk: [String: Any] = ["submittedAt": "2026-12-04T02:00:00Z", "markup": ["notes": [["id": "n1", "text": "a"], ["id": "n2", "text": "b"]]]]
        let mine: [String: Any] = ["markup": ["notes": [["id": "n1", "text": "edited"]]]]
        let out = PlanDocument.carried(mine, from: disk, notes: true)
        XCTAssertEqual(out["submittedAt"] as? String, "2026-12-04T02:00:00Z")
        XCTAssertEqual(items(out, "notes").compactMap { $0["text"] as? String }, ["edited", "b"])
        XCTAssertEqual(items(PlanDocument.carried(mine, from: disk, notes: false), "notes").count, 1)
    }

    // MARK: Where things are

    /// Every photo first, the rooms afterwards.
    func testPhotosTakenBeforeTheRoomsMoveIntoThem() {
        var doc = build(nil, [])
        for id in ["a", "bb", "ccc"] { doc = WalkthroughLog.put(meter(id, 30, room: "bathroom "), into: doc) }
        doc = WalkthroughLog.put(meter("dddd", 30, room: "Garage"), into: doc)
        XCTAssertEqual(item(doc, "a")["pos"] as? [Double], [0.5, 0.5])
        doc = build(doc, [bath])
        let room = [PlanVec(0, 0), PlanVec(2.4, 0), PlanVec(2.4, 2), PlanVec(0, 2)]
        let spots = ["a", "bb", "ccc"].compactMap { Revisit.point(item(doc, $0)["pos"]) }
        XCTAssertEqual(spots.count, 3)
        for p in spots { XCTAssertTrue(FloorArea.inside(p, room)) }
        XCTAssertGreaterThan(simd_distance(spots[0], spots[1]), 0.1, "pins don't stack")
        XCTAssertGreaterThan(simd_distance(spots[1], spots[2]), 0.1)
        XCTAssertEqual(WalkthroughLog.unplaced(doc).count, 4)
    }

    func testATapNearAWallPinsTheReadingToThatWall() {
        var doc = WalkthroughLog.put(meter("a", 42), into: build(nil, [bath]))
        doc = WalkthroughLog.place("a", at: PlanVec(0.25, 1.5), in: doc)
        let r = item(doc, "a")
        let wall = Revisit.walls(doc).first { $0.id == r["wallId"] as? String }
        XCTAssertEqual(wall?.a.x ?? 9, 0, accuracy: 0.001)
        XCTAssertEqual(wall?.b.x ?? 9, 0, accuracy: 0.001)
        XCTAssertEqual((r["pos"] as? [Double])?[0] ?? 9, 0, accuracy: 0.001)
        XCTAssertEqual((r["pos"] as? [Double])?[1] ?? 9, 1.5, accuracy: 0.001)
        XCTAssertEqual(r["wallT"] as? Double ?? 9, 0.75, accuracy: 0.001)
        XCTAssertEqual(r["room"] as? String, "Bathroom")
        XCTAssertNotNil(r["side"] as? Int)
        XCTAssertTrue(WalkthroughLog.unplaced(doc).isEmpty)
        // A floor reading stays on the floor.
        var e = meter("bb", 42)
        e.material = "floor"
        doc = WalkthroughLog.place("bb", at: PlanVec(0.25, 1.5), in: WalkthroughLog.put(e, into: doc))
        XCTAssertNil(item(doc, "bb")["wallId"])
        XCTAssertEqual(item(doc, "bb")["pos"] as? [Double], [0.25, 1.5])
    }

    /// Adding a room splits and renumbers walls; a strip-out or reading must stay on its own wall.
    func testMarksStayOnTheirWallWhenARoomIsAdded() {
        let bed = ManualRoomSpec(id: "r1", name: "Bedroom", widthM: 4, lengthM: 3)
        var doc = build(nil, [bed])
        func wall(_ d: [String: Any], _ a: PlanVec, _ b: PlanVec) -> PlanWall? {
            Revisit.walls(d).first { simd_distance($0.a, a) < 0.01 && simd_distance($0.b, b) < 0.01 }
        }
        let west = wall(doc, PlanVec(0, 0), PlanVec(0, 3))!, east = wall(doc, PlanVec(4, 0), PlanVec(4, 3))!
        var markup = doc["markup"] as? [String: Any] ?? [:]
        markup["readings"] = [["id": "w", "kind": "reading", "value": 30.0, "wallId": west.id, "wallT": 0.5, "pos": [0, 1.5]],
                              ["id": "e", "kind": "reading", "value": 30.0, "wallId": east.id, "wallT": 0.9, "pos": [4, 2.7]]]
        markup["removals"] = [["id": "x1", "item": "plasterboard", "wallId": east.id, "t0": 0.0, "t1": 1.0],
                              ["id": "x2", "item": "skirting", "wallId": west.id, "t0": 0.2, "t1": 0.6]]
        doc["markup"] = markup

        // On the north side (moves the origin), and one on the east that splits that wall at 1.8 m.
        let n = ManualFloorPlan.attachedOrigin(to: bed, edge: .north, width: 2, length: 1)
        let e = ManualFloorPlan.attachedOrigin(to: bed, edge: .east, width: 2, length: 1.8)
        let out = build(doc, [bed, ManualRoomSpec(id: "r2", name: "Hall", widthM: 2, lengthM: 1, xM: n.x, yM: n.y),
                              ManualRoomSpec(id: "r3", name: "Laundry", widthM: 2, lengthM: 1.8, xM: e.x, yM: e.y)])
        let walls = Dictionary(Revisit.walls(out).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(walls.count, Revisit.walls(out).count, "ids stay unique")
        func point(_ r: [String: Any], _ t: String) -> PlanVec? {
            guard let w = walls[r["wallId"] as? String ?? ""], let k = PlanDocument.number(r[t]) else { return nil }
            return w.a + (w.b - w.a) * k
        }
        XCTAssertLessThan(simd_distance(point(item(out, "w"), "wallT") ?? PlanVec(9, 9), PlanVec(0, 2.5)), 0.02)
        XCTAssertLessThan(simd_distance(point(item(out, "e"), "wallT") ?? PlanVec(9, 9), PlanVec(4, 3.7)), 0.02)
        let removals = items(out, "removals")
        let x2 = removals.first { ($0["id"] as? String) == "x2" } ?? [:]
        XCTAssertLessThan(simd_distance(point(x2, "t0") ?? PlanVec(9, 9), PlanVec(0, 1.6)), 0.02)
        XCTAssertLessThan(simd_distance(point(x2, "t1") ?? PlanVec(9, 9), PlanVec(0, 2.8)), 0.02)
        // The full-length strip-out of the split wall is still 3 m long, in two pieces.
        let pieces = removals.filter { ($0["id"] as? String ?? "").hasPrefix("x1") }
        XCTAssertEqual(pieces.count, 2)
        XCTAssertEqual(Set(pieces.compactMap { $0["id"] as? String }).count, 2)
        let length = pieces.reduce(0.0) { $0 + simd_distance(point($1, "t0")!, point($1, "t1")!) }
        XCTAssertEqual(length, 3, accuracy: 0.03)
        for p in pieces { XCTAssertEqual(point(p, "t0")!.x, 4, accuracy: 0.01) }
    }

    // MARK: Finish job

    func testFinishCheckAsksForWhatTheReportNeeds() {
        func kinds(_ i: [JobReadiness.Item], _ s: JobReadiness.State) -> [JobReadiness.Kind] { i.filter { $0.state == s }.map(\.kind) }
        XCTAssertEqual(kinds(JobReadiness.check(plan: nil, linked: false), .missing), [.link, .rooms, .readings, .source, .photos])

        var doc = build(nil, [bath])
        doc = WalkthroughLog.put(meter("a", nil, room: "Bathroom"), into: doc)
        XCTAssertEqual(kinds(JobReadiness.check(plan: doc, linked: nil), .missing), [.readings, .numbers, .place, .source, .photos])

        doc = WalkthroughLog.put(meter("a", 42, room: "Bathroom"), into: doc)
        doc = WalkthroughLog.put(WalkthroughEntry(id: "s", tag: .source, cause: "Shower"), into: doc)
        doc = WalkthroughLog.put(WalkthroughEntry(id: "p", tag: .overview), into: doc)
        doc = WalkthroughLog.put(WalkthroughEntry(id: "d", tag: .damage), into: doc)
        for id in ["a", "s", "p", "d"] { doc = WalkthroughLog.place(id, at: PlanVec(0.1, 1), in: doc) }
        let ready = JobReadiness.check(plan: doc, linked: true)
        XCTAssertEqual(kinds(ready, .missing), [])
        XCTAssertEqual(kinds(ready, .advice), [.voice, .reference, .equipment])
        XCTAssertEqual(JobReadiness.ordered(ready).first?.state, .advice)
    }

    func testSentMeansThisVersionArrived() {
        let t = Date(timeIntervalSince1970: 10_000)
        XCTAssertEqual(JobReadiness.sent(submittedAt: nil, status: .synced(t)), .notSent)
        XCTAssertEqual(JobReadiness.sent(submittedAt: t, status: .synced(t + 5)), .sent(t + 5))
        XCTAssertEqual(JobReadiness.sent(submittedAt: t, status: .synced(t - 60)), .sending(nil))
        XCTAssertEqual(JobReadiness.sent(submittedAt: t, status: .syncing("3 of 12")), .sending("3 of 12"))
        if case .waiting = JobReadiness.sent(submittedAt: t, status: .offline) {} else { XCTFail("offline is not sent") }
        if case .failed = JobReadiness.sent(submittedAt: t, status: .error("No space")) {} else { XCTFail("an error is not sent") }
    }

    func testMeterKeys() {
        XCTAssertEqual("42".reduce("") { MeterNumber.key(String($1), on: $0) }, "42")
        XCTAssertEqual(MeterNumber.key("9", on: "42"), "42", "never over 100")
        XCTAssertEqual(MeterNumber.key("0", on: "10"), "100")
        XCTAssertEqual(MeterNumber.key(".", on: ""), "0.")
        XCTAssertEqual(MeterNumber.key("⌫", on: "4"), "")
        XCTAssertNil(MeterNumber.value(""))
        XCTAssertNil(MeterNumber.value("120"))
        XCTAssertEqual(MeterNumber.value("16,5"), 16.5)
        XCTAssertEqual(RoughHeight.label(RoughHeight.metres("300 mm")), "300 mm")
    }
}
