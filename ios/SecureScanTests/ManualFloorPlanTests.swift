//
//  ManualFloorPlanTests.swift
//  SecureScanTests
//

import XCTest
import simd

final class ManualFloorPlanTests: XCTestCase {

    func testSingleRoomGeometryAndArea() {
        let laundry = ManualRoomSpec(id: "r1", name: "Laundry", widthM: 2.4, lengthM: 1.8, ceilingHeightM: 2.4, xM: 0, yM: 0,
                                     doors: [ManualDoorSpec(edge: .south, offsetM: 0.6, widthM: 0.82, type: "door")])
        let g = ManualFloorPlan.buildGeometry(rooms: [laundry])
        XCTAssertEqual(g.rooms.count, 1)
        XCTAssertEqual(g.rooms[0].name, "Laundry")
        XCTAssertEqual(g.rooms[0].area, 4.32, accuracy: 0.001)
        XCTAssertEqual(g.walls.count, 4)
        XCTAssertEqual(g.openings.count, 1)
        XCTAssertNotNil(g.openings[0].wallId)
    }

    func testSharedWallSplitsAtRoomCorner() {
        // Bedroom (4.0 x 3.0) with Laundry (2.0 x 1.8) attached on the East wall:
        // East wall of Bedroom (y=0..3.0) must split at y=1.8 so Laundry's shared wall (0..1.8)
        // is its own separate wall segment from Bedroom's exposed lower east wall (1.8..3.0).
        let bedroom = ManualRoomSpec(id: "r1", name: "Bedroom", widthM: 4.0, lengthM: 3.0, xM: 0, yM: 0)
        let origin = ManualFloorPlan.attachedOrigin(to: bedroom, edge: .east, width: 2.0, length: 1.8)
        let laundry = ManualRoomSpec(id: "r2", name: "Laundry", widthM: 2.0, lengthM: 1.8, xM: origin.x, yM: origin.y)

        let g = ManualFloorPlan.buildGeometry(rooms: [bedroom, laundry])
        XCTAssertEqual(g.rooms.count, 2)
        // Walls at x = 4.0 should be TWO segments: y=0..1.8 (len 1.8) and y=1.8..3.0 (len 1.2)
        let x4Walls = g.walls.filter { abs($0.a.x - 4.0) < 0.01 && abs($0.b.x - 4.0) < 0.01 }
        XCTAssertEqual(x4Walls.count, 2)
        let lengths = x4Walls.map(\.length).sorted()
        XCTAssertEqual(lengths[0], 1.2, accuracy: 0.01)
        XCTAssertEqual(lengths[1], 1.8, accuracy: 0.01)
    }

    func testMergePreservesExistingVoiceNotesAndReadings() {
        let r1 = ManualRoomSpec(id: "r1", name: "Laundry", widthM: 2.4, lengthM: 1.8)
        let first = ManualFloorPlan.buildDocument(
            existing: nil, id: "job-1", address: "12 Sample Rd, Gwelup", jobRef: "SWRESTO-261800",
            createdAt: Date(timeIntervalSince1970: 1000), now: Date(timeIntervalSince1970: 1000), rooms: [r1]
        )
        var doc = first.doc
        var markup = (doc["markup"] as? [String: Any]) ?? [:]
        markup["notes"] = [["id": "n1", "text": "Water from shower flexi hose", "source": "voice"]]
        markup["readings"] = [["id": "m1", "kind": "reading", "value": 54.0, "material": "wall", "source": "manual"]]
        doc["markup"] = markup

        // Now add Ensuite attached east
        let origin = ManualFloorPlan.attachedOrigin(to: r1, edge: .east, width: 2.6, length: 2.1)
        let r2 = ManualRoomSpec(id: "r2", name: "Ensuite", widthM: 2.6, lengthM: 2.1, xM: origin.x, yM: origin.y)
        let updated = ManualFloorPlan.buildDocument(
            existing: doc, id: "job-1", address: "12 Sample Rd, Gwelup", jobRef: "SWRESTO-261800",
            createdAt: Date(timeIntervalSince1970: 1000), now: Date(timeIntervalSince1970: 2000), rooms: [r1, r2]
        )

        XCTAssertEqual(updated.doc["scanSource"] as? String, "manual")
        let updatedMarkup = updated.doc["markup"] as? [String: Any]
        let notes = updatedMarkup?["notes"] as? [[String: Any]]
        let readings = updatedMarkup?["readings"] as? [[String: Any]]
        XCTAssertEqual(notes?.count, 1)
        XCTAssertEqual(notes?.first?["text"] as? String, "Water from shower flexi hose")
        XCTAssertEqual(readings?.count, 1)
        XCTAssertEqual(readings?.first?["value"] as? Double, 54.0)
        let report = updatedMarkup?["report"] as? [String: Any]
        XCTAssertEqual(report?["approximate"] as? Bool, true)
    }
}
