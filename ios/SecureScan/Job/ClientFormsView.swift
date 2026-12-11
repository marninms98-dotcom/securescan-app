//
//  ClientFormsView.swift
//  SecureScan
//
//  Client forms on a linked SecureSuite job: the Authority to Proceed and the
//  on-site waivers. The client signs on this phone ("Sign here now") or on
//  their own phone from a link the tech texts them ("Send the client a link").
//  Either way the server files the signed PDF on the job's documents, in the
//  report look. The wording is the server's; logic in Sync/Logic/ClientForms.swift.
//
//  The same forms, from the same server, as the SecureWorks Crew app.
//

import SwiftUI
import UIKit

struct ClientFormsView: View {
    let jobID: String
    @ObservedObject private var center = SyncCenter.shared
    @Environment(\.dismiss) private var dismiss
    @State private var state: ClientFormsState?
    @State private var problem: String?
    @State private var loading = false
    @State private var stopping: ClientFormLink?
    @State private var note: String?
    @State private var listProblem: String?
    @State private var path: [String] = []
    private let preview = ProcessInfo.processInfo.environment["SECURESCAN_PREVIEW"]

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let state { list(state) }
                else if let problem { failed(problem) }
                else { ProgressView("Loading forms…").frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Client forms")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .navigationDestination(for: String.self) { type in
                if let state, let t = state.template(type) {
                    ClientFormFlow(jobID: jobID, template: t, state: state,
                                   technicianName: center.profile?.name ?? "",
                                   startMode: ClientFormFlow.Mode(preview: preview)) {
                        path.removeAll()
                        Task { await load() }
                    }
                }
            }
        }
        .task {
            await load()
            if preview?.hasPrefix("clientforms-") == true, let first = state?.templates.first { path = [first.type] }
        }
        .confirmationDialog("Stop this link?", isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }),
                            titleVisibility: .visible, presenting: stopping) { link in
            Button("Stop the link", role: .destructive) { Task { await stop(link) } }
            Button("Keep it", role: .cancel) {}
        } message: { _ in
            Text("The client won't be able to sign from it any more.")
        }
    }

    private func list(_ s: ClientFormsState) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text([s.jobNumber, s.clientName].filter { !$0.isEmpty }.joined(separator: " · ")).font(DS.Font.bodyBold)
                    if !s.siteAddress.isEmpty { Text(s.siteAddress).font(DS.Font.caption).foregroundStyle(.secondary) }
                }
            }
            if let note {
                Section { Label(note, systemImage: "checkmark.circle.fill").foregroundStyle(DS.Color.dry) }
            }
            if let listProblem {
                Section { Label(listProblem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(DS.Color.wet) }
            }
            Section {
                ForEach(s.templates) { t in
                    NavigationLink(value: t.type) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t.title).font(DS.Font.body.weight(.medium))
                            Text(t.summary).font(DS.Font.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: { Text("Get a form signed") } footer: {
                Text("Only the insured owner or their representative can sign. A tenant can't.")
            }
            if !s.pendingLinks.isEmpty {
                Section("Waiting for the client") {
                    ForEach(s.pendingLinks) { link in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(s.title(link.type)).font(DS.Font.body.weight(.medium))
                            if let e = link.expiresAt {
                                Text("Link sent. Works until " + ClientForms.when(e) + ".").font(DS.Font.caption).foregroundStyle(.secondary)
                            }
                            HStack(spacing: 10) {
                                if let url = link.url {
                                    SecondaryButton("Copy link", icon: "doc.on.doc") {
                                        UIPasteboard.general.url = url
                                        note = "Link copied."
                                        listProblem = nil
                                    }
                                }
                                SecondaryButton("Stop", icon: "xmark", role: .destructive) { stopping = link }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            Section {
                if s.signed.isEmpty {
                    Text("Nothing signed yet.").foregroundStyle(.secondary)
                }
                ForEach(s.signed) { w in
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(DS.Color.dry)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(w.title).font(DS.Font.body.weight(.medium))
                            Text(["Signed by " + w.signerName, w.byLink ? "by link" : "in person", ClientForms.when(w.signedAt)]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(DS.Font.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if let url = w.pdfURL {
                            Link(destination: url) { Image(systemName: "doc.text").font(.system(size: 17, weight: .semibold)) }
                                .accessibilityLabel("Open the signed copy")
                        }
                    }
                }
            } header: { Text("Signed on this job") } footer: {
                Text("Signed copies are saved on the job's documents in SecureSuite.")
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await load() }
    }

    private func failed(_ words: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 34)).foregroundStyle(.secondary)
            Text(words).multilineTextAlignment(.center).font(DS.Font.body)
            SecondaryButton("Try again", icon: "arrow.clockwise") { Task { await load() } }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            state = try await center.clientForms(jobID: jobID)
            problem = nil
        } catch {
            if state == nil { problem = "Couldn't load the forms. " + ClientForms.words(error) }
        }
    }

    private func stop(_ link: ClientFormLink) async {
        do {
            try await center.stopClientFormLink(link.id)
            note = "Link stopped."
            listProblem = nil
            await load()
        } catch {
            note = nil
            listProblem = ClientForms.words(error)
        }
    }
}

// MARK: - One form

struct ClientFormFlow: View {
    enum Mode: Equatable {
        case choose, here, link
        init(preview: String?) {
            switch preview {
            case "clientforms-here": self = .here
            case "clientforms-link": self = .link
            default: self = .choose
            }
        }
    }

    let jobID: String
    let template: ClientFormTemplate
    let state: ClientFormsState
    let onFinished: () -> Void
    @State private var mode: Mode
    @State private var input = ClientForms.SignHereInput()
    @State private var clientStrokes: [[CGPoint]] = []
    @State private var techStrokes: [[CGPoint]] = []
    @State private var padSize = CGSize(width: 340, height: 170)
    @State private var requestID = UUID()
    @State private var busy = false
    @State private var problem: String?
    @State private var saved = false
    @State private var made: ClientFormLinkMade?
    @State private var copied = false
    @ObservedObject private var center = SyncCenter.shared
    @Environment(\.openURL) private var openURL

    init(jobID: String, template: ClientFormTemplate, state: ClientFormsState, technicianName: String,
         startMode: Mode = .choose, onFinished: @escaping () -> Void) {
        self.jobID = jobID
        self.template = template
        self.state = state
        self.onFinished = onFinished
        _mode = State(initialValue: startMode)
        var i = ClientForms.SignHereInput()
        i.technicianName = technicianName
        i.signerRole = state.roles.first?.value ?? "insured"
        _input = State(initialValue: i)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if saved { savedView }
                else if let made { linkReady(made) }
                else {
                    header
                    switch mode {
                    case .choose: chooser
                    case .here: signHere
                    case .link: sendLink
                    }
                }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.systemGroupedBackground))
        .navigationTitle(template.shortLabel)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saved || made != nil)
        .toolbar {
            if saved || made != nil {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { onFinished() } }
            }
        }
    }

    // MARK: Pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(template.title).font(DS.Font.headline)
            Text([state.jobNumber, state.siteAddress].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(DS.Font.caption).foregroundStyle(.secondary)
        }
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How will the client sign?").font(DS.Font.bodyBold)
            modeCard(icon: "hand.draw", title: "Sign here now",
                     caption: "Hand the client this phone. They read it and sign with a finger.") { mode = .here }
            modeCard(icon: "message", title: "Send the client a link",
                     caption: "Text them a link. They read and sign on their own phone, any time in the next 7 days.") { mode = .link }
        }
    }

    private func modeCard(icon: String, title: String, caption: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(DS.Color.accent)
                    .frame(width: 44, height: 44)
                    .background(DS.Color.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(DS.Font.bodyBold).foregroundStyle(.primary)
                    Text(caption).font(DS.Font.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var wording: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("By signing, the client confirms").font(DS.Font.captionBold).foregroundStyle(.secondary)
            ForEach(Array(template.clauses.enumerated()), id: \.offset) { i, c in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(i + 1).").font(DS.Font.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Text(c).font(DS.Font.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
    }

    private var notesField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(template.requiresNotes ? "Site notes (needed)" : "Site notes (optional)").font(DS.Font.captionBold).foregroundStyle(.secondary)
            TextField(template.notesPlaceholder, text: $input.notes, axis: .vertical)
                .lineLimit(2...6)
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private var technicianPart: some View {
        if template.requiresTechnicianSignature {
            VStack(alignment: .leading, spacing: 8) {
                Text("You sign first").font(DS.Font.bodyBold)
                TextField("Your name", text: $input.technicianName)
                    .textContentType(.name)
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                SignaturePad(strokes: $techStrokes, size: $padSize, label: "Your signature")
            }
        }
    }

    private var signHere: some View {
        VStack(alignment: .leading, spacing: 18) {
            wording
            notesField
            technicianPart
            VStack(alignment: .leading, spacing: 8) {
                Text(template.requiresTechnicianSignature ? "Now hand the phone to the client" : "The client signs").font(DS.Font.bodyBold)
                TextField("Client's full name", text: $input.signerName)
                    .textContentType(.name)
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Picker("Signing as", selection: $input.signerRole) {
                    ForEach(state.roles) { r in Text(r.label).tag(r.value) }
                }
                .pickerStyle(.segmented)
                Text("Only the insured owner or their representative can sign. A tenant can't.")
                    .font(DS.Font.caption).foregroundStyle(.secondary)
                Toggle(isOn: $input.acknowledged) {
                    Text("I have read and understood this form and agree to it.").font(DS.Font.callout)
                }
                .toggleStyle(CheckToggle())
                SignaturePad(strokes: $clientStrokes, size: $padSize, label: "Client's signature")
            }
            footer(missing: ClientForms.missingToSign(template, signHereInput), title: "Save the signed form", icon: "checkmark") {
                Task { await save() }
            }
        }
    }

    private var sendLink: some View {
        VStack(alignment: .leading, spacing: 18) {
            wording
            notesField
            technicianPart
            Text("The client reads this on their phone, picks who they are, ticks and signs. The signed copy is saved on the job by itself.")
                .font(DS.Font.caption).foregroundStyle(.secondary)
            footer(missing: ClientForms.missingToSendLink(template, technicianName: input.technicianName,
                                                          technicianSigned: !techStrokes.isEmpty, notes: input.notes),
                   title: "Make the link", icon: "link") {
                Task { await makeLink() }
            }
        }
    }

    private func footer(missing: [String], title: String, icon: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(DS.Font.callout).foregroundStyle(DS.Color.wet)
            }
            if !missing.isEmpty {
                Text(ClientForms.stillNeeded(missing)).font(DS.Font.caption).foregroundStyle(.secondary)
            }
            PrimaryButton(busy ? "Saving…" : title, icon: busy ? nil : icon, enabled: missing.isEmpty && !busy, action: action)
        }
    }

    private var savedView: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 54)).foregroundStyle(DS.Color.dry)
            Text("Signed and saved").font(DS.Font.headline)
            Text("The signed \(template.shortLabel) is saved on the job's documents in SecureSuite.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            PrimaryButton("Done", icon: nil) { onFinished() }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private func linkReady(_ m: ClientFormLinkMade) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Link ready", systemImage: "link").font(DS.Font.headline)
            Text("Text it to the client. Nothing has been sent yet.").foregroundStyle(.secondary)
            Text(m.message)
                .font(DS.Font.callout)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            if let e = m.expiresAt {
                Text("The link works until " + ClientForms.when(e) + ".").font(DS.Font.caption).foregroundStyle(.secondary)
            }
            PrimaryButton("Text it to the client", icon: "message") {
                if let url = ClientForms.smsURL(phone: m.clientPhone, message: m.message) { openURL(url) }
            }
            HStack(spacing: 10) {
                SecondaryButton(copied ? "Copied" : "Copy link", icon: "doc.on.doc") {
                    UIPasteboard.general.url = m.url
                    copied = true
                }
                ShareLink(item: m.message) {
                    Label("Share", systemImage: "square.and.arrow.up").font(DS.Font.calloutBold)
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .background(Capsule().fill(Color(.tertiarySystemFill)))
                }
            }
        }
    }

    private var signHereInput: ClientForms.SignHereInput {
        var i = input
        i.clientSigned = !clientStrokes.isEmpty
        i.technicianSigned = !techStrokes.isEmpty
        return i
    }

    // MARK: Actions

    private func save() async {
        guard let clientPNG = SignaturePad.png(clientStrokes, size: padSize) else { return }
        let techPNG = template.requiresTechnicianSignature ? SignaturePad.png(techStrokes, size: padSize) : nil
        busy = true
        defer { busy = false }
        problem = nil
        do {
            try await center.submitClientForm(ClientForms.submitBody(
                jobID: jobID, requestID: requestID, template: template, input: signHereInput,
                clientPNG: clientPNG, technicianPNG: techPNG))
            saved = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            // The same request id is kept, so trying again files one copy.
            problem = ClientForms.words(error)
        }
    }

    private func makeLink() async {
        let techPNG = template.requiresTechnicianSignature ? SignaturePad.png(techStrokes, size: padSize) : nil
        busy = true
        defer { busy = false }
        problem = nil
        do {
            made = try await center.makeClientFormLink(ClientForms.linkBody(
                jobID: jobID, requestID: requestID, template: template, notes: input.notes,
                technicianName: input.technicianName, technicianPNG: techPNG))
        } catch {
            problem = ClientForms.words(error)
        }
    }
}

// MARK: - Controls

/// A tick box that reads as one (a switch looks like a setting).
struct CheckToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 22))
                    .foregroundStyle(configuration.isOn ? DS.Color.accent : Color(.tertiaryLabel))
                configuration.label.foregroundStyle(.primary).multilineTextAlignment(.leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A finger signature box. Strokes are kept in points; `png` draws them black on white.
struct SignaturePad: View {
    @Binding var strokes: [[CGPoint]]
    @Binding var size: CGSize
    let label: String
    @State private var current: [CGPoint] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(DS.Font.captionBold).foregroundStyle(.secondary)
                Spacer()
                if !strokes.isEmpty {
                    Button("Clear") { strokes = [] }.font(DS.Font.calloutBold)
                }
            }
            GeometryReader { geo in
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white)
                    RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(.separator), lineWidth: 1)
                    if strokes.isEmpty && current.isEmpty {
                        Text("Sign here with a finger").foregroundStyle(Color(.placeholderText))
                    }
                    Path { p in
                        for s in strokes + [current] { SignaturePad.add(s, to: &p) }
                    }
                    .stroke(Color.black, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                }
                .contentShape(Rectangle())
                // High priority so a finger stroke draws instead of scrolling the form.
                .highPriorityGesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in current.append(v.location) }
                    .onEnded { _ in
                        if !current.isEmpty { strokes.append(current.count == 1 ? [current[0], current[0]] : current) }
                        current = []
                    })
                .onAppear { size = geo.size }
                .onChange(of: geo.size) { _, s in size = s }
            }
            .frame(height: 170)
            .accessibilityLabel(label)
        }
    }

    static func add(_ s: [CGPoint], to p: inout Path) {
        guard let first = s.first else { return }
        p.move(to: first)
        if s.count == 1 { p.addLine(to: first) }
        for pt in s.dropFirst() { p.addLine(to: pt) }
    }

    /// The signature as a PNG at 2x, or nil when nothing was drawn.
    static func png(_ strokes: [[CGPoint]], size: CGSize) -> Data? {
        guard !strokes.isEmpty, size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let path = UIBezierPath()
            for s in strokes {
                guard let first = s.first else { continue }
                path.move(to: first)
                if s.count == 1 { path.addLine(to: first) }
                for pt in s.dropFirst() { path.addLine(to: pt) }
            }
            path.lineWidth = 2.6
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            UIColor.black.setStroke()
            path.stroke()
        }
        return image.pngData()
    }
}

// MARK: - Entry on the job screen (… menu)

/// "Client forms" in the job screen's … menu. Needs a linked SecureSuite job,
/// because the signed copy is filed there; without one it offers the link picker.
struct ClientFormsMenuItem: View {
    let jobID: UUID
    let open: () -> Void
    @ObservedObject private var center = SyncCenter.shared

    var body: some View {
        if center.canLink {
            if center.link(for: jobID) != nil {
                Button(action: open) { Label("Client forms", systemImage: "signature") }
            } else {
                Button { center.linkingJob = jobID } label: {
                    Label("Client forms (link a SecureSuite job first)", systemImage: "signature")
                }
            }
        }
    }
}
