//
//  ManualWalkthroughView.swift
//  SecureScan
//
//  The site walk-through, for any iPhone and any job (docs/WALKTHROUGH.md):
//    1. The camera: meter readings, photos, the source, damage (SiteCameraView).
//    2. Voice notes, recording while everything else goes on.
//    3. What still needs doing: numbers, spots on the plan, rooms.
//    4. Rooms by name and rough size -> the standard plan.json, so the plan
//       editor, moisture model, Items and reports work as for a scanned job.
//       A job scanned with LiDAR keeps its scanned plan; it is not edited here.
//    5. Finish job: checked against what the report needs, then sent.
//

import SwiftUI
import PhotosUI
import UIKit
import AVFoundation

struct ManualWalkthroughView: View {
    let job: JobMeta
    /// A job made for this walk-through goes again when nothing was captured; an existing job stays.
    let discardIfEmpty: Bool
    let onDone: (UUID) -> Void
    let onCancel: () -> Void

    @StateObject private var model: WalkthroughModel
    @ObservedObject private var recorder = VoiceRecorder.shared
    @ObservedObject private var syncCenter = SyncCenter.shared

    @State private var scope: SecureSuiteJobScope?
    @State private var scopeExpanded = false
    @State private var sheet: Sheet?
    @State private var cover: Cover?
    @State private var picked: [PhotosPickerItem] = []
    @State private var leaving = false
    @State private var cameraOff: String?

    private enum Sheet: Identifiable {
        case addRoom, room(ManualRoomSpec), entries([String]), finish
        var id: String {
            switch self {
            case .addRoom: return "add"
            case .room(let r): return "room-" + r.id
            case .entries(let ids): return "entries-" + (ids.first ?? "") + "-\(ids.count)"
            case .finish: return "finish"
            }
        }
    }
    private enum Cover: String, Identifiable { case camera, place; var id: String { rawValue } }

    init(job: JobMeta, discardIfEmpty: Bool = true, onDone: @escaping (UUID) -> Void, onCancel: @escaping () -> Void) {
        self.job = job
        self.discardIfEmpty = discardIfEmpty
        self.onDone = onDone
        self.onCancel = onCancel
        _model = StateObject(wrappedValue: WalkthroughModel(job: job))
    }

    var body: some View {
        NavigationStack {
            List {
                captureSection
                todoSection
                if let scope { ScopeOfWorksSection(scope: scope, expanded: $scopeExpanded) }
                if !model.entries.isEmpty { photosSection }
                if !model.scanned { floorPlanSection }
                if !model.rooms.isEmpty && !model.scanned { wetRoomsSection }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(18)
            .navigationTitle("Site walk-through")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { close() }.disabled(leaving) }
                ToolbarItem(placement: .topBarTrailing) {
                    PhotosPicker(selection: $picked, maxSelectionCount: 20, matching: .images) {
                        Image(systemName: "photo.badge.plus")
                    }
                    .accessibilityLabel("Add photos from the library")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { dock }
            .sheet(item: $sheet) { sheetView($0) }
            .fullScreenCover(item: $cover) { c in
                switch c {
                case .camera: SiteCameraView(model: model) { cover = nil }
                case .place: PlacePhotosView(model: model) { cover = nil }
                }
            }
            .onChange(of: picked) { _, items in addFromLibrary(items) }
            .alert("Walk-through", isPresented: Binding(get: { (cameraOff ?? model.errorText) != nil && cover == nil },
                                                        set: { if !$0 { cameraOff = nil; model.errorText = nil } })) {
                Button("OK") { cameraOff = nil; model.errorText = nil }
            } message: { Text(cameraOff ?? model.errorText ?? "") }
            .alert("Voice note", isPresented: Binding(get: { recorder.problem != nil && cover == nil }, set: { if !$0 { recorder.problem = nil } })) {
                Button("OK") { recorder.problem = nil }
            } message: { Text(recorder.problem ?? "") }
        }
        .interactiveDismissDisabled()
        .onAppear {
            model.load()
            syncCenter.jobOpened(job.id)                 // another phone's changes wait until this screen closes
            preview()
        }
        .onDisappear { syncCenter.jobClosed(job.id) }
        .task { await loadScope() }
    }

    // MARK: Sections

    private var captureSection: some View {
        Section {
            HStack(spacing: DS.Space.gap) {
                Button { openCamera() } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Image(systemName: "camera.fill").font(.system(size: 24, weight: .semibold))
                        Spacer(minLength: 6)
                        Text("Camera").font(DS.Font.headline)
                        Text(countLine).font(DS.Font.caption).opacity(0.9).lineLimit(1).minimumScaleFactor(0.8).monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
                    .background(DS.Color.accent, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                }
                .buttonStyle(DSPressStyle())
                .accessibilityLabel("Open the camera. \(countLine)")
                voiceTile
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    private var countLine: String {
        let r = model.readingCount, p = model.photoCount
        if r + p == 0 { return "Readings and photos" }
        return [r > 0 ? JobReadiness.count(r, "reading") : nil, p > 0 ? JobReadiness.count(p, "photo") : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private var recording: Bool { recorder.isRecordingJob(model.folder) }

    private var voiceTile: some View {
        Button { model.toggleVoice() } label: {
            VStack(alignment: .leading, spacing: 4) {
                if model.transcribing && !recording { ProgressView().frame(height: 28) }
                else { Image(systemName: recording ? "stop.fill" : "mic.fill").font(.system(size: 24, weight: .semibold)) }
                Spacer(minLength: 6)
                Text(recording ? "Recording" : "Voice").font(DS.Font.headline)
                Group {
                    if recording, let start = recorder.startedAt {
                        TimelineView(.periodic(from: start, by: 1)) { ctx in Text(MicButton.elapsed(ctx.date.timeIntervalSince(start)) + " · tap to stop") }
                    } else {
                        Text(voiceLine)
                    }
                }
                .font(DS.Font.caption).opacity(0.9).lineLimit(1).minimumScaleFactor(0.8).monospacedDigit()
            }
            .foregroundStyle(recording ? Color.white : Color(.label))
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
            .background(recording ? DS.Color.wet : Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        }
        .buttonStyle(DSPressStyle())
        .disabled(recorder.isRecording && !recording)
    }

    private var voiceLine: String {
        if model.transcribing { return "Typing it up…" }
        let n = JobFiles.loadVoice(model.folder).count
        return n == 0 ? "Talk as you walk" : JobReadiness.count(n, "recording")
    }

    @ViewBuilder private var todoSection: some View {
        let numbers = model.needNumbers, place = model.needPlace
        let rooms = !model.scanned && model.rooms.isEmpty && !model.entries.isEmpty
        if !numbers.isEmpty || !place.isEmpty || rooms {
            Section {
                if !numbers.isEmpty {
                    todo("percent", JobReadiness.count(numbers.count, "meter photo") + " with no number", "Type what the meter showed") { sheet = .entries(numbers.map(\.id)) }
                }
                if rooms { todo("square.grid.2x2", "Add the rooms", "Your photos move into them") { sheet = .addRoom } }
                if !place.isEmpty {
                    todo("mappin.and.ellipse", "\(place.count) to put on the plan", "One tap each") { cover = .place }
                }
            } header: { Text("To do") }
        }
    }

    private func todo(_ icon: String, _ title: String, _ detail: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(DS.Color.ink)
                    .frame(width: 38, height: 38).background(DS.Color.damp, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(DS.Font.bodyBold).foregroundStyle(Color(.label))
                    Text(detail).font(DS.Font.caption).foregroundStyle(Color(.secondaryLabel))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
            }
            .padding(.vertical, 2)
        }
    }

    private var photosSection: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(model.entries) { e in
                    Button { if e.editable { sheet = .entries([e.id]) } } label: { EntryTile(entry: e, thumb: model.thumbs[e.id]) }
                        .buttonStyle(DSPressStyle())
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
        } header: { Text("Photos and readings") }
    }

    private var floorPlanSection: some View {
        Section {
            if !model.rooms.isEmpty {
                ManualPlanMiniCanvas(rooms: model.rooms, affectedRoomIDs: model.affectedRooms)
                    .frame(height: 170)
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                ForEach(model.rooms) { room in
                    Button { sheet = .room(room) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(room.name).font(DS.Font.bodyBold).foregroundStyle(Color(.label))
                                Text(String(format: "%.2f × %.2f m · %.1f m²", room.widthM, room.lengthM, room.areaM2))
                                    .font(DS.Font.caption).foregroundStyle(Color(.secondaryLabel)).monospacedDigit()
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
                        }
                    }
                }
            }
            Button { sheet = .addRoom } label: {
                Label(model.rooms.isEmpty ? "Add the first room" : "Add another room", systemImage: "plus")
                    .font(DS.Font.bodyBold)
                    .foregroundStyle(DS.Color.accent)
                    .frame(minHeight: 36)
            }
        } header: { Text("Rooms") }
    }

    private var wetRoomsSection: some View {
        Section {
            FlowLayout(spacing: DS.Space.tight) {
                ForEach(model.rooms) { r in
                    Chip(r.name, icon: model.affectedRooms.contains(r.id) ? "drop.fill" : "drop", selected: model.affectedRooms.contains(r.id)) {
                        model.toggleAffected(r.id)
                    }
                }
            }
        } header: { Text("Which rooms got wet?") }
    }

    private var dock: some View {
        HStack(spacing: DS.Space.gap) {
            SecondaryButton("Plan", icon: "map") { leave() }
            PrimaryButton(leaving ? "Saving…" : "Finish job", icon: "checkmark", enabled: !leaving) { finish() }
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

    @ViewBuilder private func sheetView(_ s: Sheet) -> some View {
        switch s {
        case .addRoom:
            ManualRoomEditorSheet(existingRooms: model.rooms, editing: nil, suggestedName: model.extraRooms.first,
                                  onSave: { model.save(room: $0); sheet = nil }, onDelete: nil, onCancel: { sheet = nil })
        case .room(let room):
            ManualRoomEditorSheet(existingRooms: model.rooms.filter { $0.id != room.id }, editing: room,
                                  onSave: { model.save(room: $0); sheet = nil },
                                  onDelete: { model.removeRoom(room.id); sheet = nil }, onCancel: { sheet = nil })
        case .entries(let ids):
            EntryEditor(model: model, ids: ids) { sheet = nil }
        case .finish:
            FinishJobSheet(jobID: job.id, onFix: fix, onClose: { sheet = nil })
        }
    }

    // MARK: Actions

    private func openCamera() {
        if SiteCamera.simulated { cover = .camera; return }
        let off = "SecureScan can't use the camera. Turn it on in Settings › SecureScan › Camera."
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: cover = .camera
        case .notDetermined:
            Task { if await AVCaptureDevice.requestAccess(for: .video) { cover = .camera } else { cameraOff = off } }
        default: cameraOff = off
        }
    }

    /// Library photos keep their order; each asks nothing now and can be named from the grid.
    private func addFromLibrary(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        picked = []
        Task {
            var failed = 0
            for i in items {
                if let data = try? await i.loadTransferable(type: Data.self) { model.keep(data, tag: .overview, room: "") } else { failed += 1 }
            }
            if failed > 0 { model.errorText = JobReadiness.count(failed, "photo") + " couldn't be read from the library." }
        }
    }

    private func finish() {
        leaving = true
        Task {
            let wasRecording = recording
            await model.settle()
            if wasRecording { model.transcribe() }
            leaving = false
            sheet = .finish
        }
    }

    private func fix(_ k: JobReadiness.Kind) {
        sheet = nil
        Task {
            try? await Task.sleep(nanoseconds: 450_000_000)      // let the sheet go first
            switch k {
            case .link: leave(link: true)
            case .rooms: sheet = .addRoom
            case .numbers: sheet = .entries(model.needNumbers.map(\.id))
            case .place: cover = .place
            case .readings, .reference, .source, .photos:
                UserDefaults.standard.set((k == .source ? WalkthroughPhotoTag.source : (k == .photos ? .overview : .reading)).key, forKey: "walkthrough.cameraMode")
                openCamera()
            case .voice: if !recording { model.toggleVoice() }
            case .equipment: leave()
            }
        }
    }

    private func close() {
        if model.hasAnything { leave() } else {
            if discardIfEmpty { model.discard() }
            onCancel()
        }
    }

    private func leave(link: Bool = false) {
        guard !leaving else { return }
        leaving = true
        Task {
            await model.settle()
            leaving = false
            onDone(job.id)
            if link {
                try? await Task.sleep(nanoseconds: 900_000_000)
                syncCenter.linkingJob = job.id
            }
        }
    }

    private func loadScope() async {
        guard let link = syncCenter.link(for: job.id) else { return }
        if let s = await syncCenter.fetchJobScope(jobID: link.jobID) { scope = s }
    }

    /// Automated screenshots only.
    private func preview() {
        guard SiteCamera.simulated, let p = ProcessInfo.processInfo.environment["SECURESCAN_PREVIEW"] else { return }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if p.hasPrefix("sitecamera") { cover = .camera }
            if p == "walkthrough-place" { cover = .place }
            if p == "walkthrough-number" { sheet = .entries(model.needNumbers.map(\.id)) }
            if p == "walkthrough-finish" { sheet = .finish }
        }
    }
}

/// One photo in the grid: its value or what it shows, and whether something is missing.
struct EntryTile: View {
    let entry: WalkthroughEntry
    let thumb: UIImage?

    var body: some View {
        Color(.tertiarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay { if let thumb { Image(uiImage: thumb).resizable().scaledToFill() } else { Image(systemName: "photo").foregroundStyle(.secondary) } }
            .overlay(alignment: .bottomLeading) { badge.padding(6) }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(WalkthroughWords.title(entry) + ". " + WalkthroughWords.detail(entry))
    }

    @ViewBuilder private var badge: some View {
        let v = entry.value
        Text(text)
            .font(v != nil && entry.tag == .reading ? DS.Font.calloutBold : DS.Font.captionBold)
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(entry.needsNumber ? DS.Color.ink : .white)
            .padding(.horizontal, 8)
            .frame(minHeight: 24)
            .background(Capsule().fill(tint))
    }

    private var text: String {
        if entry.needsNumber { return "Number?" }
        if entry.tag == .reading, let v = entry.value { return CaptureCopy.number(v) + "%" }
        return entry.tag == .source && !entry.cause.isEmpty ? entry.cause : entry.tag.short
    }

    private var tint: Color {
        if entry.needsNumber { return DS.Color.damp }
        if entry.tag == .reading, let v = entry.value {
            switch OverlayBuild.status(v, reference: entry.reference) {
            case "wet": return Color(hex: 0xC9302C)
            case "elevated": return Color(hex: 0xB86E00)
            default: return Color(hex: 0x1E7F3C)
            }
        }
        return entry.tag == .source ? Color(hex: 0x1F6FEB) : Color.black.opacity(0.62)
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
    /// A room already named on a photo, offered first.
    var suggestedName: String? = nil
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
                    if let suggestedName { name = suggestedName }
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
            if let e = editing, let same = e.doors.first, same.edge == doorEdge, e.widthM == w, e.lengthM == l {
                doors = e.doors                     // nothing moved: keep every door and window as it was
            } else {
                doors.append(ManualDoorSpec(edge: doorEdge, offsetM: max(0.1, (edgeLen - 0.82) / 2.0), widthM: 0.82, type: "door"))
            }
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
