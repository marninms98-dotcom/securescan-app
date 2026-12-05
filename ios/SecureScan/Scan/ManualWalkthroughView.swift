//
//  ManualWalkthroughView.swift
//  SecureScan
//
//  Non-LiDAR site walk-through & floor plan builder (for iPhone 11 / non-Pro
//  iPhones, or any job entered from measurements or a builder's plan):
//    1. Linked SecureSuite Scope of Works (price-free) + client Call/Text.
//    2. Continuous voice walk-through (existing VoiceRecorder + on-device transcript).
//    3. Quick room & floor plan builder (presets, L x W, attach North/South/East/West,
//       doors, live 2D mini-plan) -> writes standard Contract 1 plan.json so the
//       full Plan editor, moisture model, Items, and PDF reports work identically.
//    4. Site & moisture meter photos (native iPhone 0.5x/1x camera or library)
//       tagged as Overview, Water source, Meter reading (%), Damage, or Builder plan.
//    5. One-tap Save & Sync to SecureSuite (Supabase scan_jobs + scan-files).
//

import SwiftUI
import PhotosUI
import UIKit
import AVFoundation

enum WalkthroughPhotoTag: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case reading = "Meter reading"
    case source = "Water source"
    case damage = "Damage / strip-out"
    case builderPlan = "Builder floor plan"
    var id: String { rawValue }
}

struct WalkthroughPhotoRecord: Identifiable {
    var id: String
    var tag: WalkthroughPhotoTag
    var roomName: String
    var value: Double?
    var material: String
    var note: String
    var file: String
    var takenAt: String
}

struct ManualWalkthroughView: View {
    let job: JobMeta
    let onDone: (UUID) -> Void
    let onCancel: () -> Void

    @ObservedObject private var recorder = VoiceRecorder.shared
    @ObservedObject private var syncCenter = SyncCenter.shared

    @State private var rooms: [ManualRoomSpec] = []
    @State private var photos: [WalkthroughPhotoRecord] = []
    @State private var thumbs: [String: UIImage] = [:]
    @State private var affectedRooms: Set<String> = []
    @State private var scope: SecureSuiteJobScope?
    @State private var scopeExpanded = false

    @State private var showAddRoom = false
    @State private var editingRoom: ManualRoomSpec?
    @State private var showCamera = false
    @State private var pickedPhotoItem: PhotosPickerItem?
    @State private var pendingImageData: Data?

    @State private var transcribing = false
    @State private var finishing = false
    @State private var statusBanner: String?
    @State private var errorText: String?

    private var folder: JobFolder { JobFiles.folder(for: job.id) }
    private var manualRoomsURL: URL { folder.url.appendingPathComponent("manual-rooms.json") }
    private var hasCapturedAnything: Bool {
        !rooms.isEmpty || !photos.isEmpty || JobFiles.hasAudio(folder) || folder.hasPlan
    }

    var body: some View {
        NavigationStack {
            List {
                if let scope {
                    ScopeOfWorksSection(scope: scope, expanded: $scopeExpanded)
                }
                voiceSection
                floorPlanSection
                if !rooms.isEmpty {
                    moistureExtentSection
                }
                photosSection
                if let statusBanner {
                    Section {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.Color.dry)
                            Text(statusBanner).font(DS.Font.callout)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Site walk-through")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { handleClose() }
                        .disabled(finishing)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomDock }
            .onAppear(perform: loadExisting)
            .task { await loadLinkedScope() }
            .sheet(isPresented: $showAddRoom) {
                ManualRoomEditorSheet(
                    existingRooms: rooms,
                    editing: nil,
                    onSave: { spec in
                        rooms.append(spec)
                        persistRoomsAndPlan()
                        showAddRoom = false
                    },
                    onDelete: nil,
                    onCancel: { showAddRoom = false }
                )
            }
            .sheet(item: $editingRoom) { room in
                ManualRoomEditorSheet(
                    existingRooms: rooms.filter { $0.id != room.id },
                    editing: room,
                    onSave: { updated in
                        if let idx = rooms.firstIndex(where: { $0.id == updated.id }) {
                            rooms[idx] = updated
                        }
                        persistRoomsAndPlan()
                        editingRoom = nil
                    },
                    onDelete: {
                        rooms.removeAll { $0.id == room.id }
                        affectedRooms.remove(room.id)
                        persistRoomsAndPlan()
                        editingRoom = nil
                    },
                    onCancel: { editingRoom = nil }
                )
            }
            .fullScreenCover(isPresented: $showCamera) {
                NativeCameraPicker(
                    onCapture: { data in
                        showCamera = false
                        pendingImageData = data
                    },
                    onCancel: { showCamera = false }
                )
                .ignoresSafeArea()
            }
            .onChange(of: pickedPhotoItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        await MainActor.run {
                            pickedPhotoItem = nil
                            pendingImageData = data
                        }
                    }
                }
            }
            .sheet(isPresented: Binding(get: { pendingImageData != nil }, set: { if !$0 { pendingImageData = nil } })) {
                if let data = pendingImageData {
                    PhotoTagSheet(
                        imageData: data,
                        roomNames: rooms.map(\.name),
                        onSave: { tag, room, val, material, note in
                            pendingImageData = nil
                            saveCapturedPhoto(data: data, tag: tag, roomName: room, value: val, material: material, note: note)
                        },
                        onCancel: { pendingImageData = nil }
                    )
                }
            }
            .alert("Walk-through", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("OK") { errorText = nil }
            } message: {
                Text(errorText ?? "")
            }
        }
    }

    // MARK: Sections

    private var voiceSection: some View {
        Section {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(recorder.isRecordingJob(folder) ? "Recording walk-through…" : "Voice walk-through")
                        .font(DS.Font.bodyBold)
                    Text(voiceSubtitle)
                        .font(DS.Font.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                MicButton(recorder: recorder, folder: folder, transcribing: transcribing) {
                    toggleVoice()
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Voice transcript")
        } footer: {
            Text("Talk room by room (dimensions, water source, meter readings, strip-out). Keeps recording if your screen locks.")
        }
    }

    private var voiceSubtitle: String {
        if transcribing { return "Transcribing on this iPhone…" }
        let count = JobFiles.loadVoice(folder).count
        if recorder.isRecordingJob(folder) { return "Tap stop when finished to transcribe." }
        if count == 0 { return "Tap the mic to record your walk-through" }
        return "\(count) voice note\(count == 1 ? "" : "s") saved"
    }

    private var floorPlanSection: some View {
        Section {
            if !rooms.isEmpty {
                ManualPlanMiniCanvas(rooms: rooms, affectedRoomIDs: affectedRooms)
                    .frame(height: 170)
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                ForEach(rooms) { room in
                    Button { editingRoom = room } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(room.name).font(DS.Font.bodyBold).foregroundStyle(.primary)
                                    if affectedRooms.contains(room.id) {
                                        Text("Wet")
                                            .font(DS.Font.captionBold)
                                            .foregroundStyle(DS.Color.source)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(DS.Color.source.opacity(0.14), in: Capsule())
                                    }
                                }
                                Text(String(format: "%.2f × %.2f m · %.1f m²%@",
                                            room.widthM, room.lengthM, room.areaM2,
                                            room.doors.isEmpty ? "" : " · \(room.doors.count) door\(room.doors.count == 1 ? "" : "s")"))
                                    .font(DS.Font.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            Button { showAddRoom = true } label: {
                Label(rooms.isEmpty ? "Add first room" : "Add another room", systemImage: "plus.rectangle.on.rectangle")
                    .font(DS.Font.bodyBold)
                    .foregroundStyle(DS.Color.accent)
            }
        } header: {
            Text("Floor plan (manual)")
        } footer: {
            Text("Enter room dimensions to build a 2D floor plan without LiDAR. You can refine moisture spread with the Scrub brush on the Plan tab.")
        }
    }

    private var moistureExtentSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(rooms) { r in
                        let on = affectedRooms.contains(r.id)
                        Button {
                            toggleAffectedRoom(r)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: on ? "drop.fill" : "drop")
                                Text(r.name)
                            }
                            .font(DS.Font.calloutBold)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(on ? DS.Color.source : Color(.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(on ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Affected moisture rooms")
        } footer: {
            Text("Tap rooms affected by water to pre-shade indicative moisture extent on the plan and reports. You can scrub the exact shape on the Plan tab.")
        }
    }

    private var photosSection: some View {
        Section {
            HStack(spacing: 12) {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button { openCameraWithPermission() } label: {
                        Label("Take photo", systemImage: "camera.fill")
                            .font(DS.Font.calloutBold)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(DS.Color.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(DS.Color.accent)
                }
                PhotosPicker(selection: $pickedPhotoItem, matching: .images) {
                    Label("Library", systemImage: "photo.on.rectangle")
                        .font(DS.Font.calloutBold)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
            }
            .padding(.vertical, 4)

            if !photos.isEmpty {
                ForEach(photos) { p in
                    HStack(spacing: 10) {
                        Group {
                            if let img = thumbs[p.id] {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Color(.tertiarySystemFill)
                                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                            }
                        }
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(photoTitle(p)).font(DS.Font.calloutBold).lineLimit(1)
                            Text(photoSubtitle(p)).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { deletePhoto(p) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        } header: {
            Text("Site & meter photos (\(photos.count))")
        } footer: {
            Text("Snap room overviews, the water source, moisture meter screens, and any builder floor plan. Swipe left on a photo to remove it.")
        }
    }

    private var syncButtonTitle: String {
        if finishing { return "Saving…" }
        if !syncCenter.signedIn { return "Save to phone" }
        return syncCenter.online ? "Save & Sync" : "Save (syncs online)"
    }

    private var bottomDock: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                SecondaryButton("Open Plan", icon: "map") {
                    finishAndOpenPlan(submit: false)
                }
                .disabled(finishing)
                PrimaryButton(syncButtonTitle, icon: syncCenter.signedIn ? "icloud.and.arrow.up" : "checkmark", enabled: !finishing) {
                    finishAndOpenPlan(submit: true)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background {
            Rectangle().fill(Color(.systemBackground))
                .overlay(alignment: .top) { Rectangle().fill(Color(.separator)).frame(height: 0.5) }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    // MARK: Actions

    private func handleClose() {
        if !hasCapturedAnything {
            if recorder.isRecordingJob(folder) { recorder.stop() }
            try? JobFiles.delete(job.id)
            JobStore.shared.reload()
            onCancel()
        } else {
            finishAndOpenPlan(submit: false)
        }
    }

    private func openCameraWithPermission() {
        let msg = "SecureScan can't use the camera. Turn it on in Settings › SecureScan › Camera."
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showCamera = true
        case .notDetermined:
            Task {
                if await AVCaptureDevice.requestAccess(for: .video) {
                    await MainActor.run { showCamera = true }
                } else {
                    await MainActor.run { errorText = msg }
                }
            }
        default:
            errorText = msg
        }
    }

    private func loadExisting() {
        if let data = try? Data(contentsOf: manualRoomsURL),
           let saved = try? JobFiles.decoder().decode(ManualRoomsFile.self, from: data) {
            rooms = saved.rooms
        }
        loadPhotoRecordsFromPlan()
        loadAffectedRoomsFromPlan()
    }

    private func loadLinkedScope() async {
        guard let link = syncCenter.link(for: job.id) else { return }
        if let s = await syncCenter.fetchJobScope(jobID: link.jobID) {
            scope = s
        }
    }

    private func toggleVoice() {
        if recorder.isRecordingJob(folder) {
            recorder.stop()
            transcribeLatestVoice()
        } else if !recorder.isRecording {
            Task { _ = await recorder.start(folder: folder) }
        }
    }

    private func transcribeLatestVoice() {
        guard !transcribing else { return }
        transcribing = true
        let f = folder
        Task {
            await VoiceRecorder.shared.waitForConversions()
            let active = VoiceRecorder.shared.activeFileFor(f)
            await Task.detached(priority: .userInitiated) {
                VoiceProcessor.recover(folder: f, activeFile: active)
            }.value
            let pending = JobFiles.loadVoice(f).filter { $0.state == "saved" }
            for rec in pending {
                // Ensure plan.json exists before VoiceProcessor.apply merges notes into it.
                ensurePlanExists()
                let result = await VoiceProcessor.transcribe(folder: f, recording: rec)
                let box = TranscriptBox(result)
                _ = await Task.detached(priority: .userInitiated) {
                    try? VoiceProcessor.apply(folder: f, recording: rec, result: box.value)
                }.value
            }
            transcribing = false
            syncCenter.jobChanged(job.id)
            statusBanner = "Voice transcript saved to job."
        }
    }

    private func ensurePlanExists() {
        if !folder.hasPlan {
            let built = ManualFloorPlan.buildDocument(
                existing: nil,
                id: job.id.uuidString,
                address: job.address,
                jobRef: job.jobRef,
                createdAt: job.createdAt,
                now: Date(),
                rooms: rooms
            )
            try? PlanDocument.data(built.doc).write(to: folder.planURL, options: .atomic)
        }
    }

    private func persistRoomsAndPlan() {
        let roomsFile = ManualRoomsFile(rooms: rooms)
        if let encoded = try? JobFiles.encoder().encode(roomsFile) {
            try? encoded.write(to: manualRoomsURL, options: .atomic)
        }
        let existing = (try? Data(contentsOf: folder.planURL)).flatMap(SyncJSON.object)
        var built = ManualFloorPlan.buildDocument(
            existing: existing,
            id: job.id.uuidString,
            address: job.address,
            jobRef: job.jobRef,
            createdAt: job.createdAt,
            now: Date(),
            rooms: rooms
        )
        syncAffectedRoomsIntoDoc(&built.doc)
        do {
            try PlanDocument.data(built.doc).write(to: folder.planURL, options: .atomic)
            if let png = Thumbnailer.png(for: built.geometry) {
                try? png.write(to: folder.thumbURL, options: .atomic)
            }
            var meta = JobFiles.readMeta(folder) ?? job
            meta.roomCount = built.geometry.rooms.count
            meta.totalArea = built.geometry.rooms.reduce(0) { $0 + $1.area }
            meta.note = "Manual floor plan (no LiDAR scan)"
            try? JobFiles.writeMeta(meta, folder)
            JobStore.shared.reload()
            syncCenter.jobChanged(job.id)
        } catch {
            errorText = "Could not save floor plan: \(error.localizedDescription)"
        }
    }

    private func toggleAffectedRoom(_ room: ManualRoomSpec) {
        if affectedRooms.contains(room.id) {
            affectedRooms.remove(room.id)
        } else {
            affectedRooms.insert(room.id)
        }
        DS.Haptic.selection()
        persistRoomsAndPlan()
    }

    private func syncAffectedRoomsIntoDoc(_ doc: inout [String: Any]) {
        var markup = (doc["markup"] as? [String: Any]) ?? [:]
        var affected = ((markup["affected"] as? [[String: Any]]) ?? []).filter { item in
            let id = (item["id"] as? String) ?? ""
            return !id.hasPrefix("wt-room-")
        }
        if !affectedRooms.isEmpty, let minX = rooms.map(\.xM).min(), let minY = rooms.map(\.yM).min() {
            for r in rooms where affectedRooms.contains(r.id) {
                let x0 = PlanDocument.r3(r.xM - minX), y0 = PlanDocument.r3(r.yM - minY)
                let x1 = PlanDocument.r3(x0 + r.widthM), y1 = PlanDocument.r3(y0 + r.lengthM)
                affected.append([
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
        markup["affected"] = affected
        doc["markup"] = markup
    }

    private func loadAffectedRoomsFromPlan() {
        guard let data = try? Data(contentsOf: folder.planURL),
              let doc = SyncJSON.object(data),
              let markup = doc["markup"] as? [String: Any],
              let affected = markup["affected"] as? [[String: Any]] else { return }
        var set = Set<String>()
        for a in affected {
            if let id = a["id"] as? String, id.hasPrefix("wt-room-") {
                set.insert(String(id.dropFirst("wt-room-".count)))
            }
        }
        affectedRooms = set
    }

    private func saveCapturedPhoto(data: Data, tag: WalkthroughPhotoTag, roomName: String,
                                   value: Double?, material: String, note: String) {
        let folder = self.folder
        let pos = centerOfRoom(named: roomName)
        let jobCopy = self.job
        Task {
            let encoded = await Task.detached(priority: .userInitiated) {
                PhotoCapture.encode(jpeg: data)
            }.value
            guard let encoded else {
                errorText = "Could not process photo."
                return
            }
            try? FileManager.default.createDirectory(at: folder.photosDir, withIntermediateDirectories: true)
            let id = "p-\(UUID().uuidString.prefix(8).lowercased())"
            let previewRel = "photos/\(id).jpg"
            let fullRel = "photos/\(id)-full.jpg"
            if let preview = encoded.preview {
                try? preview.write(to: folder.url.appendingPathComponent(previewRel), options: .atomic)
            }
            if let full = encoded.full {
                try? full.write(to: folder.url.appendingPathComponent(fullRel), options: .atomic)
            }
            ensurePlanExists()
            let takenAt = PlanDocument.iso(Date())
            let dataURL = encoded.preview.map { "data:image/jpeg;base64,\($0.base64EncodedString())" }

            if let planData = try? Data(contentsOf: folder.planURL),
               var doc = SyncJSON.object(planData) {
                var markup = (doc["markup"] as? [String: Any]) ?? [:]
                let labelParts = [roomName, tag.rawValue, note].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                let fullNote = labelParts.joined(separator: " · ")

                if tag == .source {
                    var sources = (markup["sources"] as? [[String: Any]]) ?? []
                    sources.append([
                        "id": id,
                        "label": fullNote.isEmpty ? "Water source" : fullNote,
                        "type": "unknown",
                        "status": "suspected",
                        "pos": pos,
                        "photo": dataURL ?? previewRel,
                        "photoFile": previewRel,
                        "takenAt": takenAt,
                        "source": "manual",
                    ])
                    markup["sources"] = sources
                } else {
                    var readings = (markup["readings"] as? [[String: Any]]) ?? []
                    let nextN = readings.compactMap { $0["n"] as? Int }.max().map { $0 + 1 } ?? 1
                    var entry: [String: Any] = [
                        "id": id,
                        "kind": tag == .reading ? "reading" : "photo",
                        "n": nextN,
                        "material": material,
                        "reference": false,
                        "note": fullNote,
                        "pos": pos,
                        "photo": dataURL ?? previewRel,
                        "photoFile": previewRel,
                        "takenAt": takenAt,
                        "visit": "v1",
                        "source": "manual",
                    ]
                    if let value { entry["value"] = value }
                    readings.append(entry)
                    markup["readings"] = readings
                }
                doc["markup"] = markup
                doc["updatedAt"] = takenAt
                try? PlanDocument.data(doc).write(to: folder.planURL, options: .atomic)

                var meta = JobFiles.readMeta(folder) ?? jobCopy
                let readingsList = (markup["readings"] as? [[String: Any]]) ?? []
                meta.readingCount = readingsList.filter { ($0["kind"] as? String) == "reading" }.count
                try? JobFiles.writeMeta(meta, folder)
                JobStore.shared.reload()
            }

            if let preview = encoded.preview, let img = UIImage(data: preview) {
                thumbs[id] = img
            }
            photos.insert(WalkthroughPhotoRecord(
                id: id, tag: tag, roomName: roomName, value: value,
                material: material, note: note, file: previewRel, takenAt: takenAt
            ), at: 0)
            DS.Haptic.save()
            syncCenter.jobChanged(job.id)
        }
    }

    private func deletePhoto(_ p: WalkthroughPhotoRecord) {
        photos.removeAll { $0.id == p.id }
        thumbs[p.id] = nil
        PhotoFiles.remove(id: p.id, folder: folder)
        if let planData = try? Data(contentsOf: folder.planURL),
           var doc = SyncJSON.object(planData),
           var markup = doc["markup"] as? [String: Any] {
            if var sources = markup["sources"] as? [[String: Any]] {
                sources.removeAll { ($0["id"] as? String) == p.id }
                markup["sources"] = sources
            }
            if var readings = markup["readings"] as? [[String: Any]] {
                readings.removeAll { ($0["id"] as? String) == p.id }
                markup["readings"] = readings
                var meta = JobFiles.readMeta(folder) ?? job
                meta.readingCount = readings.filter { ($0["kind"] as? String) == "reading" }.count
                try? JobFiles.writeMeta(meta, folder)
            }
            doc["markup"] = markup
            doc["updatedAt"] = PlanDocument.iso(Date())
            try? PlanDocument.data(doc).write(to: folder.planURL, options: .atomic)
            JobStore.shared.reload()
            syncCenter.jobChanged(job.id)
        }
    }

    private func centerOfRoom(named name: String) -> [Double] {
        if let r = rooms.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) ?? rooms.first {
            let minX = rooms.map(\.xM).min() ?? 0
            let minY = rooms.map(\.yM).min() ?? 0
            let cx = (r.xM - minX) + r.widthM / 2.0
            let cy = (r.yM - minY) + r.lengthM / 2.0
            return [PlanDocument.r3(cx), PlanDocument.r3(cy)]
        }
        return [0.5, 0.5]
    }

    private func loadPhotoRecordsFromPlan() {
        guard let data = try? Data(contentsOf: folder.planURL),
              let doc = SyncJSON.object(data),
              let markup = doc["markup"] as? [String: Any] else { return }
        var loaded: [WalkthroughPhotoRecord] = []
        for s in (markup["sources"] as? [[String: Any]]) ?? [] {
            guard let id = s["id"] as? String else { continue }
            let file = (s["photoFile"] as? String) ?? "photos/\(id).jpg"
            loaded.append(WalkthroughPhotoRecord(
                id: id, tag: .source, roomName: "", value: nil, material: "wall",
                note: (s["label"] as? String) ?? "", file: file, takenAt: (s["takenAt"] as? String) ?? ""
            ))
        }
        for r in (markup["readings"] as? [[String: Any]]) ?? [] {
            guard let id = r["id"] as? String else { continue }
            let file = (r["photoFile"] as? String) ?? "photos/\(id).jpg"
            let kind = (r["kind"] as? String) ?? "photo"
            let tag: WalkthroughPhotoTag = kind == "reading" ? .reading : .overview
            loaded.append(WalkthroughPhotoRecord(
                id: id, tag: tag, roomName: "", value: PlanDocument.number(r["value"]),
                material: (r["material"] as? String) ?? "wall",
                note: (r["note"] as? String) ?? "", file: file, takenAt: (r["takenAt"] as? String) ?? ""
            ))
        }
        let ordered = Array(loaded.reversed())
        photos = ordered
        let f = folder
        Task {
            let decoded = await Task.detached(priority: .utility) { () -> [String: UIImage] in
                var map: [String: UIImage] = [:]
                for p in ordered {
                    if let d = try? Data(contentsOf: f.url.appendingPathComponent(p.file)), let img = UIImage(data: d) {
                        map[p.id] = img
                    }
                }
                return map
            }.value
            thumbs = decoded
        }
    }

    private func photoTitle(_ p: WalkthroughPhotoRecord) -> String {
        if let v = p.value { return "\(p.tag.rawValue) · \(Int(v.rounded()))%" }
        return p.tag.rawValue
    }

    private func photoSubtitle(_ p: WalkthroughPhotoRecord) -> String {
        [p.roomName, p.material, p.note].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func finishAndOpenPlan(submit: Bool) {
        guard !finishing else { return }
        finishing = true
        let wasRecording = recorder.isRecordingJob(folder)
        if wasRecording { recorder.stop() }
        Task {
            if wasRecording {
                await VoiceRecorder.shared.waitForConversions()
            }
            persistRoomsAndPlan()
            if submit {
                syncCenter.submitJobToOffice(job.id)
            }
            finishing = false
            onDone(job.id)
        }
    }
}

// MARK: - Scope of Works Card (Price-Free)

struct ScopeOfWorksSection: View {
    let scope: SecureSuiteJobScope
    @Binding var expanded: Bool

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    if !scope.builderRef.isEmpty {
                        LabeledContent("Builder ref", value: scope.builderRef).font(DS.Font.callout)
                    }
                    if !scope.clientName.isEmpty {
                        LabeledContent("Client", value: scope.clientName).font(DS.Font.callout)
                    }
                    if !scope.clientPhone.isEmpty,
                       let telURL = URL(string: "tel:\(scope.clientPhone.filter { $0.isNumber || $0 == "+" })") {
                        Link(destination: telURL) {
                            Label("Call \(scope.clientPhone)", systemImage: "phone.fill")
                                .font(DS.Font.calloutBold)
                        }
                    }
                    if !scope.summary.isEmpty {
                        Text(scope.summary)
                            .font(DS.Font.callout)
                            .foregroundStyle(.primary)
                            .padding(.top, 2)
                    }
                    if !scope.scopeItems.isEmpty {
                        ForEach(Array(scope.scopeItems.enumerated()), id: \.offset) { idx, item in
                            Text("\(idx + 1). \(item)")
                                .font(DS.Font.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass").foregroundStyle(DS.Color.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Scope of works · \(scope.jobNumber.isEmpty ? "Linked job" : scope.jobNumber)")
                            .font(DS.Font.calloutBold)
                        if !scope.clientName.isEmpty {
                            Text(scope.clientName).font(DS.Font.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Mini 2D Floor Plan Preview

struct ManualPlanMiniCanvas: View {
    let rooms: [ManualRoomSpec]
    var affectedRoomIDs: Set<String> = []

    var body: some View {
        Canvas { ctx, size in
            guard !rooms.isEmpty else { return }
            let minX = rooms.map(\.xM).min() ?? 0
            let maxX = rooms.map(\.maxX).max() ?? 1
            let minY = rooms.map(\.yM).min() ?? 0
            let maxY = rooms.map(\.maxY).max() ?? 1
            let pad: CGFloat = 14
            let spanX = max(maxX - minX, 0.5)
            let spanY = max(maxY - minY, 0.5)
            let scale = min((size.width - pad * 2) / spanX, (size.height - pad * 2) / spanY)
            let offX = (size.width - spanX * scale) / 2
            let offY = (size.height - spanY * scale) / 2

            for r in rooms {
                let rect = CGRect(
                    x: offX + (r.xM - minX) * scale,
                    y: offY + (r.yM - minY) * scale,
                    width: r.widthM * scale,
                    height: r.lengthM * scale
                )
                let fill = affectedRoomIDs.contains(r.id) ? DS.Color.source.opacity(0.22) : DS.Color.accent.opacity(0.10)
                ctx.fill(Path(rect), with: .color(fill))
                ctx.stroke(Path(rect), with: .color(Color(.label)), lineWidth: 2)
                let label = Text("\(r.name)\n\(String(format: "%.1f×%.1fm", r.widthM, r.lengthM))")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.primary)
                ctx.draw(label, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Add / Edit Room Sheet

struct ManualRoomEditorSheet: View {
    let existingRooms: [ManualRoomSpec]
    let editing: ManualRoomSpec?
    let onSave: (ManualRoomSpec) -> Void
    let onDelete: (() -> Void)?
    let onCancel: () -> Void

    @State private var name = "Laundry"
    @State private var widthText = "2.4"
    @State private var lengthText = "1.8"
    @State private var ceilingText = "2.4"
    @State private var attachRoomID: String?
    @State private var attachEdge: ManualEdge = .east
    @State private var addDoorEdge: ManualEdge? = .south
    @FocusState private var focusedField: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("Room name") {
                    TextField("Room name", text: $name)
                        .font(DS.Font.body)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(ManualFloorPlan.roomPresets, id: \.self) { preset in
                                Button(preset) { name = preset }
                                    .font(DS.Font.captionBold)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(name == preset ? DS.Color.accent : Color(.tertiarySystemFill), in: Capsule())
                                    .foregroundStyle(name == preset ? .white : .primary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section("Dimensions (metres)") {
                    HStack {
                        Text("Width (m)")
                        Spacer()
                        TextField("2.4", text: $widthText)
                            .keyboardType(.decimalPad)
                            .focused($focusedField)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                    HStack {
                        Text("Length (m)")
                        Spacer()
                        TextField("1.8", text: $lengthText)
                            .keyboardType(.decimalPad)
                            .focused($focusedField)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                    HStack {
                        Text("Ceiling height (m)")
                        Spacer()
                        TextField("2.4", text: $ceilingText)
                            .keyboardType(.decimalPad)
                            .focused($focusedField)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                }

                if editing == nil, !existingRooms.isEmpty {
                    Section("Position next to") {
                        Picker("Attach to", selection: Binding(
                            get: { attachRoomID ?? existingRooms.last?.id ?? "" },
                            set: { attachRoomID = $0 }
                        )) {
                            ForEach(existingRooms) { r in
                                Text(r.name).tag(r.id)
                            }
                        }
                        Picker("Side", selection: $attachEdge) {
                            ForEach(ManualEdge.allCases) { edge in
                                Text(edge.title).tag(edge)
                            }
                        }
                    }
                }

                Section("Door") {
                    Picker("Door wall", selection: $addDoorEdge) {
                        Text("None").tag(Optional<ManualEdge>.none)
                        ForEach(ManualEdge.allCases) { edge in
                            Text(edge.title).tag(Optional(edge))
                        }
                    }
                }

                if let onDelete {
                    Section {
                        Button("Remove room", role: .destructive, action: onDelete)
                    }
                }
            }
            .navigationTitle(editing == nil ? "Add room" : "Edit room")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: commit).fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = false }
                }
            }
            .onAppear {
                if let e = editing {
                    name = e.name
                    widthText = String(format: "%.2f", e.widthM)
                    lengthText = String(format: "%.2f", e.lengthM)
                    ceilingText = String(format: "%.2f", e.ceilingHeightM)
                    addDoorEdge = e.doors.first?.edge
                } else {
                    attachRoomID = existingRooms.last?.id
                }
            }
        }
    }

    private func commit() {
        let w = max(0.4, Double(widthText.replacingOccurrences(of: ",", with: ".")) ?? 2.4)
        let l = max(0.4, Double(lengthText.replacingOccurrences(of: ",", with: ".")) ?? 1.8)
        let c = max(1.8, Double(ceilingText.replacingOccurrences(of: ",", with: ".")) ?? 2.4)
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines).ifEmpty("Room \(existingRooms.count + 1)")

        let origin: (x: Double, y: Double)
        if let e = editing {
            origin = (e.xM, e.yM)
        } else if let anchorID = attachRoomID ?? existingRooms.last?.id,
                  let anchor = existingRooms.first(where: { $0.id == anchorID }) {
            origin = ManualFloorPlan.attachedOrigin(to: anchor, edge: attachEdge, width: w, length: l)
        } else {
            origin = (0, 0)
        }

        var doors: [ManualDoorSpec] = []
        if let doorEdge = addDoorEdge {
            let edgeLen = (doorEdge == .north || doorEdge == .south) ? w : l
            doors.append(ManualDoorSpec(edge: doorEdge, offsetM: max(0.1, (edgeLen - 0.82) / 2.0), widthM: 0.82, type: "door"))
        }

        let spec = ManualRoomSpec(
            id: editing?.id ?? "r\(existingRooms.count + 1)-\(UUID().uuidString.prefix(4).lowercased())",
            name: cleanName,
            widthM: w,
            lengthM: l,
            ceilingHeightM: c,
            xM: origin.x,
            yM: origin.y,
            doors: doors
        )
        onSave(spec)
    }
}

// MARK: - Tag Captured Photo Sheet

struct PhotoTagSheet: View {
    let imageData: Data
    let roomNames: [String]
    let onSave: (WalkthroughPhotoTag, String, Double?, String, String) -> Void
    let onCancel: () -> Void

    // The tag starts as the one picked last: a walk-through takes meter photos
    // in a row, and on Butler (SWRESTO-261800) 16 meter photos were saved as
    // "Overview" with no number because the sheet always reset to Overview.
    @AppStorage("walkthrough.lastPhotoTag") private var lastTagRaw = WalkthroughPhotoTag.overview.rawValue
    @State private var tag: WalkthroughPhotoTag = .overview
    @State private var roomName = ""
    @State private var readingText = ""
    @State private var material = "wall"
    @State private var note = ""
    @State private var previewImage: UIImage?
    @FocusState private var readingFocused: Bool

    private let materials = ["wall", "skirting", "floor", "ceiling", "cabinetry", "other"]

    /// The typed meter reading, or nil when it is not a number.
    private var readingValue: Double? {
        let t = readingText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(t), v.isFinite, v >= 0, v <= 100 else { return nil }
        return v
    }

    var body: some View {
        NavigationStack {
            Form {
                if let ui = previewImage {
                    Section {
                        Image(uiImage: ui)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 220)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                Section("What does this show?") {
                    Picker("Type", selection: $tag) {
                        ForEach(WalkthroughPhotoTag.allCases) { t in
                            Text(t.rawValue).tag(t)
                        }
                    }
                    if !roomNames.isEmpty {
                        Picker("Room", selection: $roomName) {
                            Text("Select room").tag("")
                            ForEach(roomNames, id: \.self) { r in Text(r).tag(r) }
                        }
                    } else {
                        TextField("Room (e.g. Laundry)", text: $roomName)
                    }
                }
                if tag == .reading {
                    Section("Moisture meter reading") {
                        HStack {
                            Text("Reading (%)")
                            Spacer()
                            TextField("e.g. 48", text: $readingText)
                                .keyboardType(.decimalPad)
                                .focused($readingFocused)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 100)
                        }
                        Picker("Surface", selection: $material) {
                            ForEach(materials, id: \.self) { m in Text(m.capitalized).tag(m) }
                        }
                    }
                }
                Section("Label / note") {
                    TextField("Where: e.g. wall beside shower, 150 mm up", text: $note)
                }
            }
            .navigationTitle("Tag photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        lastTagRaw = tag.rawValue
                        onSave(tag, roomName, readingValue, material, note)
                    }
                    .fontWeight(.semibold)
                    // A meter reading needs its number: the report cannot use
                    // one without it.
                    .disabled(tag == .reading && readingValue == nil)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { readingFocused = false }
                }
            }
            .onAppear {
                if let last = WalkthroughPhotoTag(rawValue: lastTagRaw) { tag = last }
                if tag == .reading { readingFocused = true }
                if roomName.isEmpty, let first = roomNames.first { roomName = first }
                if previewImage == nil {
                    let data = imageData
                    Task.detached(priority: .userInitiated) {
                        let img = UIImage(data: data)
                        await MainActor.run { previewImage = img }
                    }
                }
            }
        }
    }
}

// MARK: - Native iPhone Camera Wrapper (supports 0.5x & 1x on iPhone 11)

struct NativeCameraPicker: UIViewControllerRepresentable {
    let onCapture: (Data) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCapture: onCapture, onCancel: onCancel) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onCapture: (Data) -> Void
        let onCancel: () -> Void
        init(onCapture: @escaping (Data) -> Void, onCancel: @escaping () -> Void) {
            self.onCapture = onCapture
            self.onCancel = onCancel
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onCancel() }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage,
               let data = img.jpegData(compressionQuality: 0.85) {
                onCapture(data)
            } else {
                onCancel()
            }
        }
    }
}
