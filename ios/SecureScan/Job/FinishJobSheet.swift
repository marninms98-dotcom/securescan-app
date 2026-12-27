//
//  FinishJobSheet.swift
//  SecureScan
//
//  "Finish job": what the office still needs from the visit, while there is
//  still time to get it, then one button that sends the job and says when it
//  has really arrived on SecureSuite (or that it is waiting for signal).
//

import SwiftUI

struct FinishJobSheet: View {
    let jobID: UUID
    /// Go and fix one of the items (nil: that one can't be fixed from here).
    let onFix: (JobReadiness.Kind) -> Void
    let onClose: () -> Void

    @ObservedObject private var center = SyncCenter.shared
    @State private var items: [JobReadiness.Item] = []
    @State private var submittedAt: Date?
    @State private var arrived: Date?
    @State private var sending = false
    @State private var loaded = false
    @State private var justSent = false

    private var folder: JobFolder { JobFiles.folder(for: jobID) }
    private var missing: Int { items.filter { $0.state == .missing }.count }
    private var state: JobReadiness.Sent {
        let s = JobReadiness.sent(submittedAt: submittedAt, status: center.status(jobID))
        if case .sent = s, arrived == nil { return .sending(nil) }
        return s
    }

    var body: some View {
        NavigationStack {
            List {
                if submittedAt != nil { Section { sentRow } }
                Section {
                    ForEach(JobReadiness.ordered(items)) { row($0) }
                } header: {
                    if loaded { Text(missing == 0 ? "The office has what it needs" : "Still needed for the report") }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Finish job")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", action: onClose) } }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                PrimaryButton(buttonTitle, icon: "paperplane.fill", enabled: loaded && !sending) { send() }
                    .padding(.horizontal, DS.Space.margin)
                    .padding(.vertical, 10)
                    .background(.bar)
            }
        }
        .task { await refresh() }
        .task(id: center.status(jobID)) { await confirmArrival() }
        .onChange(of: center.linkVersion) { _, _ in Task { await refresh() } }
    }

    private var buttonTitle: String {
        if sending { return "Sending…" }
        let verb = submittedAt == nil ? "Send to office" : "Send again"
        return missing == 0 ? verb : "\(verb) anyway · \(missing) missing"
    }

    private var sentRow: some View {
        let (icon, tint, title, detail): (String, Color, String, String) = {
            switch state {
            case .sent(let d): return ("checkmark.circle.fill", DS.Color.dry, "The office has it", "Everything arrived at " + d.formatted(date: .omitted, time: .shortened))
            case .sending(let t): return ("arrow.up.circle", DS.Color.accent, "Sending", t ?? "Keep the app open until this is done")
            case .waiting(let w): return ("clock.fill", DS.Color.damp, "Not sent yet", w)
            case .failed(let w): return ("exclamationmark.triangle.fill", DS.Color.wet, "Not sent", w)
            case .notSent: return ("circle", .secondary, "Not sent", "")
            }
        }()
        return HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 26, weight: .semibold)).foregroundStyle(tint).frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DS.Font.bodyBold)
                if !detail.isEmpty { Text(detail).font(DS.Font.callout).foregroundStyle(.secondary).monospacedDigit() }
            }
            Spacer(minLength: 0)
            if case .failed = state { Button("Retry") { center.retryNow(jobID) }.font(DS.Font.calloutBold).buttonStyle(.borderless) }
        }
        .padding(.vertical, 4)
    }

    private func row(_ i: JobReadiness.Item) -> some View {
        Button { if i.state != .ok { onFix(i.kind) } } label: {
            HStack(spacing: 14) {
                Image(systemName: i.state == .ok ? "checkmark.circle.fill" : (i.state == .missing ? "exclamationmark.circle.fill" : "circle.dashed"))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(i.state == .ok ? DS.Color.dry : (i.state == .missing ? DS.Color.damp : Color(.tertiaryLabel)))
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(i.title).font(i.state == .missing ? DS.Font.bodyBold : DS.Font.body).foregroundStyle(i.state == .ok ? .secondary : .primary)
                    if !i.detail.isEmpty { Text(i.detail).font(DS.Font.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                if i.state != .ok { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(i.state != .ok)          // not .disabled: that fades the ticks too far to read outside
    }

    private func refresh() async {
        let plan = await PlanFile.read(folder)
        let waiting = JobFiles.loadVoice(folder).filter { $0.state == "saved" || $0.state == "recording" }.count
        items = JobReadiness.check(plan: plan, linked: center.canLink ? center.link(for: jobID) != nil : nil, voiceWaiting: waiting)
        submittedAt = SyncTime.parse(plan?["submittedAt"])
        loaded = true
        await confirmArrival()
    }

    private func send() {
        sending = true
        justSent = true
        arrived = nil
        DS.Haptic.save()
        center.submitJobToOffice(jobID) {
            Task {
                await refresh()
                sending = false
            }
        }
    }

    /// "Saved" has to mean this version, not one from before the last change.
    private func confirmArrival() async {
        guard submittedAt != nil, case .synced(let d?) = center.status(jobID) else { arrived = nil; return }
        let done = await center.isUpToDate(jobID)
        if done, justSent { justSent = false; DS.Haptic.success() }
        arrived = done ? d : nil
    }
}
