//
//  WalkthroughDemo.swift
//  SecureScan
//
//  Debug builds only (automated screenshots): a made-up walk-through with drawn
//  stand-in photos. SECURESCAN_PREVIEW=walkthrough... / sitecamera... opens it.
//

import SwiftUI

#if DEBUG
enum WalkthroughDemo {
    @MainActor static func job(empty: Bool) -> JobMeta? {
        guard let job = try? JobFiles.create(address: "12 Sample Rd, Testwood, WA", jobRef: "DEMO-WALK", demo: true) else { return nil }
        if empty { return job }
        let folder = JobFiles.folder(for: job.id)
        let bath = ManualRoomSpec(id: "r1", name: "Bathroom", widthM: 2.6, lengthM: 2.1,
                                  doors: [ManualDoorSpec(edge: .south, offsetM: 0.4)])
        let o = ManualFloorPlan.attachedOrigin(to: bath, edge: .south, width: 3.6, length: 3.2)
        let bed = ManualRoomSpec(id: "r2", name: "Bedroom", widthM: 3.6, lengthM: 3.2, xM: o.x, yM: o.y)
        let rooms = [bath, bed]
        if let d = try? JobFiles.encoder().encode(ManualRoomsFile(rooms: rooms)) { try? d.write(to: folder.url.appendingPathComponent("manual-rooms.json")) }
        var doc = ManualFloorPlan.buildDocument(existing: nil, id: job.id.uuidString, address: job.address, jobRef: job.jobRef,
                                                createdAt: job.createdAt, now: Date(), rooms: rooms).doc
        doc = ManualFloorPlan.withAffected(doc, rooms: rooms, affected: ["r2"])
        func add(_ i: Int, _ tag: WalkthroughPhotoTag, _ room: String, _ value: Double?, at p: PlanVec?, material: String = "wall", height: Double? = nil, cause: String = "") {
            let id = "p-demo\(i)"
            if let data = SiteCameraStandIn.photo(reading: value.map(CaptureCopy.number) ?? "33").jpegData(compressionQuality: 0.8),
               let shot = PhotoCapture.encode(jpeg: data) { _ = PhotoFiles.write(shot, id: id, folder: folder) }
            let e = WalkthroughEntry(id: id, tag: tag, room: room, value: value, material: material, heightM: height, cause: cause,
                                     file: "photos/\(id).jpg", takenAt: PlanDocument.iso(Date(timeIntervalSinceNow: Double(i) - 600)))
            doc = WalkthroughLog.put(e, photo: "photos/\(id).jpg", into: doc)
            if let p { doc = WalkthroughLog.place(id, at: p, in: doc) }
        }
        add(1, .overview, "Bathroom", nil, at: PlanVec(1.3, 1.0))
        add(2, .source, "Bathroom", nil, at: PlanVec(0.2, 0.4), cause: "Shower")
        add(3, .reading, "Bathroom", 42, at: PlanVec(0.1, 1.2), height: 0.3)
        add(4, .reading, "Bathroom", 18, at: PlanVec(1.4, 0.1), height: 0.6)
        add(5, .reading, "Bedroom", 9, at: PlanVec(3.5, 3.4), height: 0.3)
        add(6, .reading, "Bedroom", 36, at: nil, material: "skirting")
        add(7, .reading, "Bedroom", nil, at: nil)
        add(8, .damage, "Bedroom", nil, at: nil)
        try? PlanDocument.data(doc).write(to: folder.planURL, options: .atomic)
        return job
    }
}
#endif
