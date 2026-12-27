//
//  SiteCameraView.swift
//  SecureScan
//
//  The walk-through's camera screen. One screen for the whole room: meter
//  readings, photos, the source and damage. The photo is kept the moment it is
//  taken; a meter photo then asks for its number on big keys, and "Later"
//  keeps it for the to-do list. Same look as the LiDAR capture screen.
//

import SwiftUI
import UIKit

struct SiteCameraView: View {
    @ObservedObject var model: WalkthroughModel
    let onClose: () -> Void

    @StateObject private var camera = SiteCamera()
    @ObservedObject private var recorder = VoiceRecorder.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage("walkthrough.cameraMode") private var modeKey = WalkthroughPhotoTag.reading.key
    @AppStorage("walkthrough.material") private var lastMaterial = "wall"
    @State private var room = ""
    @State private var tray: Tray?
    @State private var still: UIImage?
    @State private var number = ""
    @State private var toast: Toast?
    @State private var toastTask: Task<Void, Never>?
    @State private var namingRoom = false
    @State private var typedRoom = ""
    @State private var flash = false

    private enum Tray: Equatable { case number(String), source(String) }
    private struct Toast: Equatable { var text: String; var undo: String? }

    static let modes: [WalkthroughPhotoTag] = [.reading, .overview, .source, .damage]
    private var mode: WalkthroughPhotoTag { WalkthroughPhotoTag(key: modeKey) ?? .reading }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            picture
            controls
        }
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .bottom) { trayView }
        .dsSurface(.camera)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            camera.start()
            DS.Haptic.prepare()
            if room.isEmpty { room = model.entries.first { !$0.room.isEmpty }?.room ?? model.roomChoices.first ?? "" }
            UIApplication.shared.isIdleTimerDisabled = true
            preview()
        }
        .onDisappear {
            camera.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: phase) { _, p in
            if p == .active { camera.start(); recorder.ensureRunning() }
            if p == .background { camera.stop() }
        }
        .alert("Room name", isPresented: $namingRoom) {
            TextField("e.g. Bedroom 2", text: $typedRoom)
            Button("Use") { pickRoom(typedRoom); typedRoom = "" }
            Button("Cancel", role: .cancel) { typedRoom = "" }
        }
        .alert("Camera", isPresented: Binding(get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } })) {
            Button("OK") { model.errorText = nil }
        } message: { Text(model.errorText ?? "") }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: DS.Space.tight) {
            OutlinePill("Done", action: onClose)
            Spacer(minLength: 0)
            roomMenu
            Spacer(minLength: 0)
            mic
        }
        .padding(.horizontal, 12)
        .frame(height: 56)
    }

    private var roomMenu: some View {
        Menu {
            ForEach(model.roomChoices, id: \.self) { r in
                Button { pickRoom(r) } label: { if r == room { Label(r, systemImage: "checkmark") } else { Text(r) } }
            }
            Menu("Another room") {
                ForEach(model.roomSuggestions, id: \.self) { r in Button(r) { pickRoom(r) } }
            }
            Button { namingRoom = true } label: { Label("Type a name", systemImage: "keyboard") }
        } label: {
            HStack(spacing: 6) {
                Text(room.isEmpty ? "Which room?" : room).font(DS.Font.bodyBold).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold))
            }
            .foregroundStyle(room.isEmpty ? DS.Color.modeOn : .white)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(room.isEmpty ? "Choose the room" : "Room: \(room)")
    }

    @ViewBuilder private var mic: some View {
        if recorder.isRecordingJob(model.folder), let start = recorder.startedAt {
            Button { model.toggleVoice() } label: {
                HStack(spacing: 6) {
                    Circle().fill(DS.Color.wet).frame(width: 8, height: 8)
                    TimelineView(.periodic(from: start, by: 1)) { ctx in
                        Text(MicButton.elapsed(ctx.date.timeIntervalSince(start))).font(DS.Font.calloutBold).monospacedDigit()
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .overlay(Capsule().strokeBorder(DS.Color.wet, lineWidth: 1.5))
                .frame(minHeight: 44)
                .contentShape(Capsule())
            }
            .buttonStyle(DSPressStyle())
            .accessibilityLabel("Stop recording")
        } else {
            OutlineCircle("mic", label: "Record voice note") { model.toggleVoice() }
                .disabled(recorder.isRecording)
                .frame(minWidth: 72, alignment: .trailing)
        }
    }

    // MARK: Picture

    private var picture: some View {
        Color.black
            .aspectRatio(3 / 4, contentMode: .fit)
            .overlay {
                if SiteCamera.simulated {
                    Image(uiImage: SiteCameraStandIn.photo()).resizable().scaledToFill()
                } else {
                    SiteCameraPreview(camera: camera) { shoot() }
                }
            }
            .overlay { if let still { Image(uiImage: still).resizable().scaledToFill() } }
            .overlay { if flash { Color.white.opacity(0.7) } }
            .overlay(alignment: .top) { if tray == nil { hint } }
            .overlay(alignment: .bottomTrailing) { if tray == nil { sideControls } }
            .overlay(alignment: .bottomLeading) { if tray == nil { toastView } }
            .overlay { if let p = camera.problem { CameraCapsule(text: p, icon: "camera.fill") } }
            .clipped()
            .frame(maxWidth: .infinity)
            .layoutPriority(1)
    }

    private var hint: some View {
        Text(hintText)
            .font(DS.Font.calloutBold)
            .foregroundStyle(DS.Color.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.94), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.top, 12)
            .opacity(model.entries.contains { $0.tag == mode } ? 0 : 1)
    }

    private var hintText: String {
        switch mode {
        case .reading: return "Get the meter's number in the photo"
        case .overview: return "Step back and show the whole wall"
        case .source: return "Show where the water came from"
        default: return "Show what has to come out"
        }
    }

    private var sideControls: some View {
        VStack(spacing: 10) {
            if camera.hasTorch {
                IconButton(camera.torch ? "flashlight.on.fill" : "flashlight.off.fill", label: camera.torch ? "Torch off" : "Torch on",
                           tint: camera.torch ? DS.Color.damp : nil) { camera.toggleTorch() }
            }
            if camera.hasUltraWide {
                ZoomToggle(state: .available, ultra: Binding(get: { camera.ultra }, set: { camera.setUltra($0) }), vertical: true) { _ in }
            }
        }
        .padding(12)
    }

    @ViewBuilder private var toastView: some View {
        if let toast {
            HStack(spacing: 10) {
                Text(toast.text).font(DS.Font.calloutBold).foregroundStyle(.white).lineLimit(2)
                if let id = toast.undo {
                    Button("Undo") {
                        model.delete(id)
                        DS.Haptic.undo()
                        say("Removed", undo: nil)
                    }
                    .font(DS.Font.calloutBold).foregroundStyle(DS.Color.modeOn)
                    .frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .dsCapsule()
            .padding(12)
            .transition(.opacity)
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                ForEach(Self.modes) { m in
                    Button {
                        guard m != mode else { return }
                        DS.Haptic.selection()
                        modeKey = m.key
                    } label: {
                        Text(m.short.uppercased())
                            .font(.system(size: 14, weight: .semibold)).tracking(1.1)
                            .foregroundStyle(m == mode ? DS.Color.modeOn : Color.white.opacity(0.6))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(m == mode ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            HStack {
                lastShot.frame(maxWidth: .infinity, alignment: .leading)
                shutter
                Color.clear.frame(height: 1).frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 24)
            Text(shutterWords)
                .font(DS.Font.callout)
                .foregroundStyle(DS.Color.onCameraSecondary)
                .frame(minHeight: 22)
        }
        .padding(.top, 4)
        .padding(.bottom, 8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var shutter: some View {
        Button { shoot() } label: {
            ZStack {
                Circle().strokeBorder(Color.white.opacity(0.95), lineWidth: 4).frame(width: 84, height: 84)
                Circle().fill(mode == .reading ? DS.Color.accent : .white).frame(width: 68, height: 68)
                if mode == .reading {
                    Image(systemName: "percent").font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                }
            }
            .opacity(camera.running && !camera.busy ? 1 : 0.5)
            .contentShape(Circle())
        }
        .buttonStyle(ShutterPressStyle())
        .disabled(!camera.running || camera.busy || tray != nil)
        .accessibilityLabel(shutterWords)
    }

    private var shutterWords: String {
        switch mode {
        case .reading: return "Photograph the meter"
        case .source: return "Photograph the source"
        case .damage: return "Photograph the damage"
        default: return "Take photo"
        }
    }

    private var lastShot: some View {
        Button(action: onClose) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let id = model.entries.first?.id, let img = model.thumbs[id] {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.12)
                    }
                }
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white, lineWidth: 1.5))
                if !model.entries.isEmpty {
                    Text("\(model.entries.count)").font(DS.Font.captionBold).monospacedDigit()
                        .foregroundStyle(DS.Color.ink)
                        .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 22)
                        .background(Capsule().fill(.white))
                        .offset(x: 9, y: -9)
                }
            }
        }
        .buttonStyle(DSPressStyle())
        .accessibilityLabel("\(model.entries.count) captured. See them all")
    }

    // MARK: Trays

    @ViewBuilder private var trayView: some View {
        if let tray {
            VStack(alignment: .leading, spacing: DS.Space.gap) {
                switch tray {
                case .number(let id): numberTray(id)
                case .source(let id): sourceTray(id)
                }
            }
            .padding(DS.Space.margin)
            .background {
                UnevenRoundedRectangle(topLeadingRadius: DS.Radius.card, topTrailingRadius: DS.Radius.card, style: .continuous)
                    .fill(Color(hex: 0x15181C)).ignoresSafeArea(edges: .bottom)
            }
            .transition(.move(edge: .bottom))
        }
    }

    @ViewBuilder private func numberTray(_ id: String) -> some View {
        let e = model.entry(id)
        HStack(alignment: .center, spacing: DS.Space.gap) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(number.isEmpty ? "–" : number).font(DS.Font.value(44)).foregroundStyle(.white).contentTransition(.numericText())
                Text("%").font(DS.Font.value(20)).foregroundStyle(DS.Color.onCameraSecondary)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Chip("Dry ref", icon: e?.reference == true ? "checkmark" : nil, selected: e?.reference == true) {
                model.change(id) { $0.reference.toggle() }
            }
            SecondaryButton("Later") { later() }
        }
        if room.isEmpty { chips(model.roomChoices + model.roomSuggestions, selected: "") { r in pickRoom(r); model.change(id) { $0.room = r } } }
        chips(CaptureCopy.materials.map(\.name), selected: CaptureCopy.materialName(e?.material ?? "wall")) { name in
            guard let key = CaptureCopy.materials.first(where: { $0.name == name })?.key else { return }
            lastMaterial = key
            model.change(id) { $0.material = key; if ["floor", "ceiling"].contains(key) { $0.heightM = nil } }
        }
        if !["floor", "ceiling"].contains(e?.material ?? "wall") {
            chips(RoughHeight.labels, selected: RoughHeight.label(e?.heightM)) { l in
                model.change(id) { $0.heightM = $0.heightM == RoughHeight.metres(l) ? nil : RoughHeight.metres(l) }
            }
        }
        KeyPad { press($0) }
        PrimaryButton(MeterNumber.value(number) == nil ? "Type what the meter shows" : "Save · \(number)%", enabled: MeterNumber.value(number) != nil) { saveNumber(id) }
    }

    @ViewBuilder private func sourceTray(_ id: String) -> some View {
        let e = model.entry(id)
        Text("What caused it?").font(DS.Font.bodyBold).foregroundStyle(.white)
        FlowLayout(spacing: DS.Space.tight) {
            ForEach(CaptureCopy.causes, id: \.self) { c in
                Chip(c, selected: e?.cause == c) { model.change(id) { $0.cause = c }; DS.Haptic.selection() }
            }
        }
        HStack(spacing: DS.Space.tight) {
            Chip("Suspected", selected: e?.confirmed != true) { model.change(id) { $0.confirmed = false } }
            Chip("Confirmed", selected: e?.confirmed == true) { model.change(id) { $0.confirmed = true } }
        }
        PrimaryButton("Done") {
            close()
            DS.Haptic.save()
            say("Source saved", undo: id)
        }
    }

    private func chips(_ names: [String], selected: String, _ pick: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DS.Space.tight) {
                ForEach(names, id: \.self) { n in Chip(n, selected: n == selected) { pick(n); DS.Haptic.selection() } }
            }
            .padding(.trailing, 24)
        }
        .mask(FadeEdge())
    }

    // MARK: Actions

    private func shoot() {
        guard tray == nil, camera.running, !camera.busy else { return }
        let tag = mode, inRoom = room, material = lastMaterial
        withAnimation(.easeOut(duration: 0.06)) { flash = true }
        camera.capture { data in
            withAnimation(.easeOut(duration: 0.2)) { flash = false }
            guard let data else {
                DS.Haptic.warning()
                say("That one didn't take. Try again.", undo: nil)
                return
            }
            let id = model.keep(data, tag: tag, room: inRoom, material: material)
            DS.Haptic.save()
            switch tag {
            case .reading:
                number = ""
                freeze(data)
                withAnimation(DS.Motion.tray) { tray = .number(id) }
            case .source:
                freeze(data)
                withAnimation(DS.Motion.tray) { tray = .source(id) }
            default:
                say(tag == .damage ? "Damage photo saved" : "Photo saved", undo: id)
            }
        }
    }

    /// The picture holds still while its number is typed, so the meter can be read off it.
    private func freeze(_ data: Data) {
        Task {
            let img = await Task.detached(priority: .userInitiated) { UIImage(data: data)?.preparingThumbnail(of: Self.fit(data)) }.value
            if tray != nil { still = img }
        }
    }

    nonisolated private static func fit(_ data: Data) -> CGSize {
        guard let s = UIImage(data: data)?.size, s.width > 0, s.height > 0 else { return CGSize(width: 900, height: 1200) }
        let k = min(1, 1400 / max(s.width, s.height))
        return CGSize(width: s.width * k, height: s.height * k)
    }

    private func press(_ k: String) {
        number = MeterNumber.key(k, on: number)
        DS.Haptic.selection()
    }

    private func saveNumber(_ id: String) {
        guard let v = MeterNumber.value(number) else { return }
        model.change(id) { $0.value = v }
        DS.Haptic.save()
        let text = "\(number)% saved"
        close()
        say(text, undo: id)
    }

    private func later() {
        close()
        say("Kept. Add its number later.", undo: nil)
    }

    private func close() {
        withAnimation(DS.Motion.tray) { tray = nil }
        still = nil
        number = ""
    }

    private func pickRoom(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        room = n
        model.useRoom(n)
        DS.Haptic.selection()
    }

    private func say(_ text: String, undo: String?) {
        toastTask?.cancel()
        withAnimation(DS.Motion.tray) { toast = Toast(text: text, undo: undo) }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: undo == nil ? 2_500_000_000 : 6_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(DS.Motion.tray) { toast = nil }
        }
    }

    /// Automated screenshots only.
    private func preview() {
        guard SiteCamera.simulated else { return }
        let env = ProcessInfo.processInfo.environment["SECURESCAN_PREVIEW"]
        if env == "sitecamera-number" || env == "sitecamera-source" {
            modeKey = env == "sitecamera-number" ? "meter" : "source"
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                shoot()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if env == "sitecamera-number" { number = "42" }
            }
        } else if env == "sitecamera" { modeKey = "meter" }
    }
}
