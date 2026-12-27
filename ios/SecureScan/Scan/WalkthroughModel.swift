//
//  WalkthroughModel.swift
//  SecureScan
//
//  The state of a site walk-through: rooms, photos and meter readings, voice.
//  Every change goes to plan.json through PlanFile, one after another. A photo
//  is on disk and in the plan before anything is asked about it.
//

import SwiftUI
import UIKit

@MainActor
final class WalkthroughModel: ObservableObject {
    let job: JobMeta
    let folder: JobFolder

    @Published private(set) var rooms: [ManualRoomSpec] = []
    @Published private(set) var affectedRooms: Set<String> = []
    /// Newest first.
    @Published private(set) var entries: [WalkthroughEntry] = []
    @Published private(set) var thumbs: [String: UIImage] = [:]
    /// The plan as saved, for the plan drawings and the finish check.
    @Published private(set) var plan: [String: Any]?
    /// The plan came from a LiDAR scan: its rooms are not edited here.
    @Published private(set) var scanned = false
    @Published private(set) var transcribing = false
    /// Photos being saved right now.
    @Published private(set) var saving = 0
    @Published var errorText: String?
    /// Rooms named on the camera before they are on the plan.
    @Published private(set) var extraRooms: [String] = []

    private var roomsURL: URL { folder.url.appendingPathComponent("manual-rooms.json") }
    private var loaded = false

    init(job: JobMeta) {
        self.job = job
        self.folder = JobFiles.folder(for: job.id)
        self.scanned = !JobFiles.folder(for: job.id).roomFiles().isEmpty
    }

    // MARK: Read

    func load() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: roomsURL),
           let saved = try? JobFiles.decoder().decode(ManualRoomsFile.self, from: data) { rooms = saved.rooms }
        Task {
            let doc = await PlanFile.read(folder)
            // A room renamed in the plan editor keeps that name here.
            let names = Dictionary((doc?["rooms"] as? [[String: Any]] ?? []).compactMap { r -> (String, String)? in
                guard let id = r["id"] as? String, let n = r["name"] as? String, !n.isEmpty else { return nil }
                return (id, n)
            }, uniquingKeysWith: { a, _ in a })
            for i in rooms.indices { if let n = names[rooms[i].id] { rooms[i].name = n } }
            let marked = ((doc?["markup"] as? [String: Any])?["affected"] as? [[String: Any]] ?? [])
                .compactMap { $0["id"] as? String }.filter { $0.hasPrefix("wt-room-") }.map { String($0.dropFirst("wt-room-".count)) }
            affectedRooms = Set(marked)
            show(doc)
        }
    }

    private func show(_ doc: [String: Any]?) {
        plan = doc
        guard let doc else { return }
        scanned = ManualFloorPlan.isScanned(doc) || !folder.roomFiles().isEmpty
        let saved = WalkthroughLog.entries(doc).reversed().map { e -> WalkthroughEntry in
            guard var mine = newest[e.id] else { return e }         // changed since that was written
            mine.n = e.n
            mine.placed = e.placed
            return mine
        }
        let have = Set(saved.map(\.id))
        entries = entries.filter { waiting.contains($0.id) && !have.contains($0.id) } + saved
        let known = Set(roomNames.map { $0.lowercased() })
        for e in entries where !e.room.isEmpty && !known.contains(e.room.lowercased()) && !extraRooms.contains(e.room) { extraRooms.append(e.room) }
        loadThumbs(doc)
    }

    private func loadThumbs(_ doc: [String: Any]) {
        let wanted = entries.filter { thumbs[$0.id] == nil }
        guard !wanted.isEmpty else { return }
        let folder = self.folder
        // Items added in the plan editor carry their photo inside the plan, not as a file.
        let markup = doc["markup"] as? [String: Any] ?? [:]
        var inline: [String: String] = [:]
        for r in (markup["readings"] as? [[String: Any]] ?? []) + (markup["sources"] as? [[String: Any]] ?? []) {
            if let id = r["id"] as? String, let p = r["photo"] as? String { inline[id] = p }
        }
        Task {
            let made = await Task.detached(priority: .utility) { () -> [String: UIImage] in
                var out: [String: UIImage] = [:]
                for e in wanted {
                    if let img = ItemsModel.thumbnail(e.file, folder: folder, side: 360) ?? inline[e.id].flatMap({ ItemsModel.thumbnail($0, folder: folder, side: 360) }) {
                        out[e.id] = img
                    }
                }
                return out
            }.value
            thumbs.merge(made) { a, _ in a }
        }
    }

    /// Room names to pick from: the plan's, then ones used on photos.
    var roomNames: [String] {
        let onPlan = scanned ? (plan?["rooms"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
                             : rooms.map(\.name)
        return onPlan
    }
    var roomChoices: [String] {
        let have = Set(roomNames.map { $0.lowercased() })
        return roomNames + extraRooms.filter { !have.contains($0.lowercased()) }
    }
    /// Names worth offering that aren't in use yet.
    var roomSuggestions: [String] {
        let have = Set(roomChoices.map { $0.lowercased() })
        return ManualFloorPlan.roomPresets.filter { !have.contains($0.lowercased()) }
    }
    func useRoom(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, !roomChoices.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) else { return }
        extraRooms.append(n)
    }

    var readingCount: Int { entries.filter { $0.tag == .reading && $0.value != nil }.count }
    var photoCount: Int { entries.count - readingCount }
    var needNumbers: [WalkthroughEntry] { entries.filter { $0.needsNumber && $0.editable }.reversed() }
    /// Oldest first, so placing follows the walk. Empty until there is a plan to place on.
    var needPlace: [WalkthroughEntry] {
        guard let plan, !((plan["rooms"] as? [Any]) ?? []).isEmpty else { return [] }
        return WalkthroughLog.unplaced(plan)
    }
    func entry(_ id: String) -> WalkthroughEntry? { entries.first { $0.id == id } }

    var hasAnything: Bool { !rooms.isEmpty || !entries.isEmpty || JobFiles.hasAudio(folder) || folder.hasPlan }

    // MARK: Photos

    /// Keeps a photo now; its number, room and note can follow. Returns its id at once.
    @discardableResult
    func keep(_ data: Data, tag: WalkthroughPhotoTag, room: String, material: String = "wall") -> String {
        let id = "p-\(UUID().uuidString.prefix(8).lowercased())"
        let e = WalkthroughEntry(id: id, tag: tag, room: room, material: material, file: "photos/\(id).jpg",
                                 takenAt: PlanDocument.iso(Date()))
        entries.insert(e, at: 0)
        useRoom(room)
        waiting.insert(id)
        saving += 1
        let folder = self.folder
        let previous = photoSaves
        photoSaves = Task {
            await previous?.value                                   // one full-size photo in memory at a time, in order
            let shot = await Task.detached(priority: .userInitiated) { () -> CapturedPhoto? in
                guard let p = PhotoCapture.encode(jpeg: data), PhotoFiles.write(p, id: id, folder: folder) else { return nil }
                return p
            }.value
            saving -= 1
            guard let shot else {
                waiting.remove(id)
                newest[id] = nil
                entries.removeAll { $0.id == id }
                errorText = "That photo couldn't be saved. Check the iPhone has free space, then take it again."
                return
            }
            if let t = shot.card ?? shot.thumb { thumbs[id] = t }
            // The number may have been typed while the photo was being written; deleted means deleted.
            guard let now = newest[id] ?? entry(id) else {
                waiting.remove(id)
                PhotoFiles.remove(id: id, folder: folder)
                return
            }
            let url = shot.preview.map { "data:image/jpeg;base64," + $0.base64EncodedString() }
            await write { WalkthroughLog.put(now, photo: url, into: $0) }
            waiting.remove(id)
            if let latest = newest[id] {                             // typed while that was written
                if latest != now { await write { WalkthroughLog.put(latest, into: $0) } }
                if newest[id] == latest { newest[id] = nil }
            }
        }
        return id
    }
    private var photoSaves: Task<Void, Never>?
    /// Photos taken but not in plan.json yet.
    private var waiting = Set<String>()
    /// Changes made here that plan.json doesn't have yet.
    private var newest: [String: WalkthroughEntry] = [:]

    /// Value, room, height, note... of one entry.
    func change(_ id: String, _ body: (inout WalkthroughEntry) -> Void) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        var e = entries[i]
        body(&e)
        guard e != entries[i] else { return }
        entries[i] = e
        useRoom(e.room)
        newest[id] = e
        // Not in the plan yet: `keep` writes the latest version itself.
        guard !waiting.contains(id) else { return }
        Task {
            await write { WalkthroughLog.put(e, into: $0) }
            if newest[id] == e { newest[id] = nil }
        }
    }

    func delete(_ id: String) {
        entries.removeAll { $0.id == id }
        thumbs[id] = nil
        newest[id] = nil
        let folder = self.folder
        Task {
            await write { WalkthroughLog.remove(id, from: $0) }
            PhotoFiles.remove(id: id, folder: folder)
        }
    }

    func place(_ id: String, at p: PlanVec) {
        Task { await write { WalkthroughLog.place(id, at: p, in: $0) } }
    }

    // MARK: Rooms

    func save(room: ManualRoomSpec) {
        if let i = rooms.firstIndex(where: { $0.id == room.id }) { rooms[i] = room } else { rooms.append(room) }
        extraRooms.removeAll { $0.caseInsensitiveCompare(room.name) == .orderedSame }
        saveRooms()
    }

    func removeRoom(_ id: String) {
        rooms.removeAll { $0.id == id }
        affectedRooms.remove(id)
        saveRooms()
    }

    func toggleAffected(_ id: String) {
        if affectedRooms.contains(id) { affectedRooms.remove(id) } else { affectedRooms.insert(id) }
        DS.Haptic.selection()
        saveRooms()
    }

    private func saveRooms() { Task { await writeRooms() } }

    private func writeRooms() async {
        guard !scanned else { return }
        if let data = try? JobFiles.encoder().encode(ManualRoomsFile(rooms: rooms)) { try? data.write(to: roomsURL, options: .atomic) }
        let rooms = self.rooms, wet = affectedRooms, job = self.job
        await write { doc in
            let built = ManualFloorPlan.buildDocument(existing: doc, id: job.id.uuidString, address: job.address, jobRef: job.jobRef,
                                                      createdAt: job.createdAt, now: Date(), rooms: rooms)
            return ManualFloorPlan.withAffected(built.doc, rooms: rooms, affected: wet)
        }
        let g = ManualFloorPlan.buildGeometry(rooms: rooms)
        if !g.rooms.isEmpty, let png = Thumbnailer.png(for: g) { try? png.write(to: folder.thumbURL, options: .atomic) }
        writeMeta { m in
            m.roomCount = g.rooms.count
            m.totalArea = g.rooms.reduce(0) { $0 + $1.area }
            m.note = "Manual floor plan (no LiDAR scan)"
        }
    }

    // MARK: Writing

    private func write(_ change: @escaping ([String: Any]) -> [String: Any]) async {
        let job = self.job
        let saved = await PlanFile.update(folder, orCreate: { Self.emptyPlan(job) }) { doc in
            var out = change(doc)
            out["updatedAt"] = PlanDocument.iso(Date())
            return out
        }
        guard let saved else {
            errorText = "That couldn't be saved. Check the iPhone has free space."
            return
        }
        show(saved)
        writeMeta { $0.readingCount = readingCount }
        SyncCenter.shared.jobChanged(job.id)
    }

    private func writeMeta(_ change: (inout JobMeta) -> Void) {
        var m = JobFiles.readMeta(folder) ?? job
        change(&m)
        try? JobFiles.writeMeta(m, folder)
        JobStore.shared.reload()
    }

    nonisolated private static func emptyPlan(_ job: JobMeta) -> [String: Any] {
        ManualFloorPlan.buildDocument(existing: nil, id: job.id.uuidString, address: job.address, jobRef: job.jobRef,
                                      createdAt: job.createdAt, now: Date(), rooms: []).doc
    }

    // MARK: Voice

    func toggleVoice() {
        let r = VoiceRecorder.shared
        if r.isRecordingJob(folder) {
            r.stop()
            transcribe()
        } else if !r.isRecording {
            Task { _ = await r.start(folder: folder) }
        }
    }

    var voiceWaiting: Int { JobFiles.loadVoice(folder).filter { $0.state == "saved" || $0.state == "recording" }.count }

    func transcribe() {
        guard !transcribing else { return }
        transcribing = true
        let folder = self.folder
        Task {
            await VoiceRecorder.shared.waitForConversions()
            let active = VoiceRecorder.shared.activeFileFor(folder)
            await Task.detached(priority: .userInitiated) { VoiceProcessor.recover(folder: folder, activeFile: active) }.value
            await write { $0 }                                       // the notes need a plan to go into
            for rec in JobFiles.loadVoice(folder).filter({ $0.state == "saved" }) {
                let box = TranscriptBox(await VoiceProcessor.transcribe(folder: folder, recording: rec))
                await Task.detached(priority: .userInitiated) { try? VoiceProcessor.apply(folder: folder, recording: rec, result: box.value) }.value
            }
            transcribing = false
            await write { $0 }
        }
    }

    // MARK: Leaving

    /// Every photo written, the rooms in the plan, the recording closed.
    func settle() async {
        let r = VoiceRecorder.shared
        if r.isRecordingJob(folder) { r.stop() }
        await r.waitForConversions()
        await photoSaves?.value
        if !scanned && !rooms.isEmpty { await writeRooms() } else { await write { $0 } }
    }

    /// Nothing was captured: the job folder goes again.
    func discard() {
        let r = VoiceRecorder.shared
        if r.isRecordingJob(folder) { r.stop() }
        JobStore.shared.delete(job.id)
    }
}
