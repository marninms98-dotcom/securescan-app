//
//  EntryEditor.swift
//  SecureScan
//
//  One walk-through photo or reading: its picture, number, room, height and
//  note. Opened from the grid, or in turn for every meter photo that still
//  needs its number (Save goes straight to the next one).
//

import SwiftUI

struct EntryEditor: View {
    @ObservedObject var model: WalkthroughModel
    /// The entries to go through; one for a tap on the grid.
    let ids: [String]
    let onClose: () -> Void

    @State private var index = 0
    @State private var number = ""
    @State private var note = ""
    @State private var namingRoom = false
    @State private var typedRoom = ""
    @State private var confirmDelete = false
    @FocusState private var typing: Bool

    private var id: String { ids.indices.contains(index) ? ids[index] : "" }
    private var last: Bool { index >= ids.count - 1 }

    var body: some View {
        NavigationStack {
            Group {
                if let e = model.entry(id) { form(e) } else { Color.clear.onAppear(perform: next) }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(ids.count > 1 ? "\(index + 1) of \(ids.count)" : (model.entry(id)?.tag.rawValue ?? ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { commit(); onClose() } }
                ToolbarItem(placement: .destructiveAction) {
                    Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                        .tint(DS.Color.remove)
                        .accessibilityLabel("Delete")
                }
            }
            .confirmationDialog("Delete this photo?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { model.delete(id); DS.Haptic.undo(); next() }
            }
            .alert("Room name", isPresented: $namingRoom) {
                TextField("e.g. Bedroom 2", text: $typedRoom)
                Button("Use") { let r = typedRoom; typedRoom = ""; model.change(id) { $0.room = r } }
                Button("Cancel", role: .cancel) { typedRoom = "" }
            }
        }
        .onAppear(perform: fill)
    }

    private func form(_ e: WalkthroughEntry) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Group {
                    if let img = model.thumbs[e.id] { Image(uiImage: img).resizable().scaledToFit() }
                    else { Color(.tertiarySystemFill).frame(height: 160) }
                }
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                .frame(maxWidth: .infinity, maxHeight: typing ? 210 : 280)      // the number stays in view above the keyboard

                if e.tag == .reading {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Meter shows").font(DS.Font.bodyBold)
                        Spacer()
                        TextField("–", text: $number)
                            .font(DS.Font.value(34))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($typing)
                            .frame(width: 130)
                        Text("%").font(DS.Font.value(20)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                    row("On the") {
                        ForEach(CaptureCopy.materials, id: \.key) { m in
                            Chip(m.name, selected: e.material == m.key) { model.change(e.id) { $0.material = m.key } }
                        }
                    }
                    if !["floor", "ceiling"].contains(e.material) {
                        row("About how high") {
                            ForEach(RoughHeight.labels, id: \.self) { l in
                                Chip(l, selected: RoughHeight.label(e.heightM) == l) {
                                    model.change(e.id) { $0.heightM = $0.heightM == RoughHeight.metres(l) ? nil : RoughHeight.metres(l) }
                                }
                            }
                        }
                    }
                    Toggle("Dry reference (an unaffected wall)", isOn: Binding(get: { e.reference }, set: { v in model.change(e.id) { $0.reference = v } }))
                        .font(DS.Font.body)
                }
                if e.tag == .source {
                    row("Cause") {
                        ForEach(CaptureCopy.causes, id: \.self) { c in Chip(c, selected: e.cause == c) { model.change(e.id) { $0.cause = c } } }
                    }
                    row("How sure") {
                        Chip("Suspected", selected: !e.confirmed) { model.change(e.id) { $0.confirmed = false } }
                        Chip("Confirmed", selected: e.confirmed) { model.change(e.id) { $0.confirmed = true } }
                    }
                }
                row("Room") {
                    ForEach(model.roomChoices, id: \.self) { r in
                        Chip(r, selected: e.room.caseInsensitiveCompare(r) == .orderedSame) { model.change(e.id) { $0.room = r } }
                    }
                    ForEach(model.roomSuggestions, id: \.self) { r in Chip(r, icon: "plus") { model.change(e.id) { $0.room = r } } }
                    Chip("Type", icon: "keyboard") { namingRoom = true }
                }
                row("What it shows") {
                    ForEach(WalkthroughPhotoTag.allCases) { t in
                        Chip(t.short, selected: e.tag == t) { commit(); model.change(e.id) { $0.tag = t } }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Note").font(DS.Font.captionBold).foregroundStyle(.secondary)
                    TextField("e.g. beside the shower", text: $note, axis: .vertical)
                        .font(DS.Font.body)
                        .lineLimit(1...4)
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                }
            }
            .padding(DS.Space.margin)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PrimaryButton(last ? "Save" : "Save and next", enabled: e.tag != .reading || number.isEmpty || MeterNumber.value(number) != nil) { commit(); next() }
                .padding(.horizontal, DS.Space.margin)
                .padding(.vertical, 8)
                .background(.bar)
        }
    }

    private func row<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(DS.Font.captionBold).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: DS.Space.tight) { content() } }
        }
    }

    private func fill() {
        guard let e = model.entry(id) else { return }
        number = e.value.map(CaptureCopy.number) ?? ""
        note = e.note
        if e.needsNumber { typing = true }
    }

    private func commit() {
        let typed = note.trimmingCharacters(in: .whitespacesAndNewlines), text = number
        model.change(id) { e in
            e.note = typed
            if e.tag == .reading {
                if let v = MeterNumber.value(text) { e.value = v } else if text.trimmingCharacters(in: .whitespaces).isEmpty { e.value = nil }
            }
        }
    }

    private func next() {
        guard !last else { onClose(); return }
        index += 1
        fill()
    }
}
