//
//  PlacePhotosView.swift
//  SecureScan
//
//  Puts walk-through photos and readings where they were taken: the photo on
//  top, the plan under it, one tap per photo and it moves to the next. A tap
//  near a wall lands on that wall, which is what the wall drawing and the
//  readings table of the report are made from.
//

import SwiftUI

struct PlacePhotosView: View {
    @ObservedObject var model: WalkthroughModel
    let onClose: () -> Void

    @State private var queue: [String] = []
    @State private var index = 0
    @State private var pin: PlanVec?
    @State private var moving = false

    private var current: WalkthroughEntry? { queue.indices.contains(index) ? model.entry(queue[index]) : nil }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let e = current {
                    photo(e)
                    Text("Tap where this was taken")
                        .font(DS.Font.bodyBold)
                        .padding(.top, 14)
                    PlanTapCanvas(plan: model.plan ?? [:], pin: pin, highlight: e.id) { p in place(e.id, p) }
                        .padding(DS.Space.margin)
                } else {
                    ContentUnavailableView {
                        Label("All on the plan", systemImage: "checkmark.circle.fill")
                    } description: {
                        Text("Every photo and reading has its spot.")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(queue.isEmpty || current == nil ? "On the plan" : "\(index + 1) of \(queue.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done", action: onClose) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack(spacing: DS.Space.gap) {
                    if current == nil {
                        PrimaryButton("Done", icon: "checkmark", action: onClose)
                    } else {
                        SecondaryButton("Back", icon: "chevron.left") { step(-1) }.disabled(index == 0).opacity(index == 0 ? 0.4 : 1)
                        Spacer()
                        SecondaryButton("Skip", icon: "chevron.right") { step(1) }
                    }
                }
                .padding(.horizontal, DS.Space.margin)
                .padding(.vertical, 10)
            }
        }
        .onAppear { if queue.isEmpty { queue = model.needPlace.map(\.id) } }
    }

    private func photo(_ e: WalkthroughEntry) -> some View {
        Group {
            if let img = model.thumbs[e.id] {
                Image(uiImage: img).resizable().scaledToFit()
            } else {
                Color(.tertiarySystemFill).overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            Text(WalkthroughWords.title(e))
                .font(DS.Font.calloutBold).foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Capsule().fill(Color.black.opacity(0.65)))
                .fixedSize()
                .padding(8)
        }
        .frame(maxWidth: .infinity, maxHeight: 250)
        .padding(.horizontal, DS.Space.margin)
        .padding(.top, 8)
        .id(e.id)
    }

    private func place(_ id: String, _ p: PlanVec) {
        guard !moving else { return }
        moving = true
        pin = p
        DS.Haptic.save()
        model.place(id, at: p)
        Task {
            try? await Task.sleep(nanoseconds: 450_000_000)      // long enough to see where it landed
            moving = false
            step(1)
        }
    }

    private func step(_ by: Int) {
        pin = nil
        withAnimation(DS.Motion.tray) { index = min(max(index + by, 0), queue.count) }
    }
}

/// The plan's rooms and walls with the pins on it; a tap gives the plan point.
struct PlanTapCanvas: View {
    let plan: [String: Any]
    var pin: PlanVec?
    var highlight: String?
    let onTap: (PlanVec) -> Void

    private struct Drawing {
        var rooms: [(name: String, poly: [PlanVec])]
        var walls: [PlanWall]
        var openings: [(PlanVec, PlanVec)]
        var pins: [(id: String, pos: PlanVec, color: Color)]
        var min: PlanVec
        var max: PlanVec
    }

    var body: some View {
        let d = drawing
        GeometryReader { geo in
            let t = Fit(size: geo.size, min: d.min, max: d.max)
            Canvas { ctx, _ in draw(d, t, ctx) }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { g in onTap(t.plan(g.location)) })
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .accessibilityLabel("Floor plan. Tap where the photo was taken")
    }

    private struct Fit {
        let k: CGFloat, dx: CGFloat, dy: CGFloat, min: PlanVec
        init(size: CGSize, min lo: PlanVec, max hi: PlanVec) {
            let pad: CGFloat = 26
            let w = CGFloat(Swift.max(hi.x - lo.x, 0.5)), h = CGFloat(Swift.max(hi.y - lo.y, 0.5))
            k = Swift.max(1, Swift.min((size.width - 2 * pad) / w, (size.height - 2 * pad) / h))
            dx = (size.width - w * k) / 2
            dy = (size.height - h * k) / 2
            min = lo
        }
        func view(_ p: PlanVec) -> CGPoint { CGPoint(x: dx + CGFloat(p.x - min.x) * k, y: dy + CGFloat(p.y - min.y) * k) }
        func plan(_ p: CGPoint) -> PlanVec { PlanVec(Double((p.x - dx) / k) + min.x, Double((p.y - dy) / k) + min.y) }
    }

    private var drawing: Drawing {
        let rooms = (plan["rooms"] as? [[String: Any]] ?? []).map { r in
            (name: r["name"] as? String ?? "", poly: (r["polygon"] as? [Any] ?? []).compactMap { Revisit.point($0) })
        }
        let walls = Revisit.walls(plan)
        let openings = (plan["openings"] as? [[String: Any]] ?? []).compactMap { o -> (PlanVec, PlanVec)? in
            guard let a = Revisit.point(o["a"]), let b = Revisit.point(o["b"]) else { return nil }
            return (a, b)
        }
        let markup = plan["markup"] as? [String: Any] ?? [:]
        let damp = PlanDocument.number((markup["thresholds"] as? [String: Any])?["damp"]) ?? 15
        let wet = PlanDocument.number((markup["thresholds"] as? [String: Any])?["wet"]) ?? 20
        var pins: [(id: String, pos: PlanVec, color: Color)] = []
        for s in markup["sources"] as? [[String: Any]] ?? [] where placed(s) {
            if let p = Revisit.point(s["pos"]) { pins.append((s["id"] as? String ?? "", p, DS.Color.source)) }
        }
        for r in markup["readings"] as? [[String: Any]] ?? [] where placed(r) && (r["kind"] as? String) != "boundary" {
            guard let p = Revisit.point(r["pos"]) else { continue }
            let c: Color = PlanDocument.number(r["value"]).map { $0 >= wet ? DS.Color.wet : ($0 >= damp ? DS.Color.damp : DS.Color.dry) } ?? DS.Color.grey(5)
            pins.append((r["id"] as? String ?? "", p, c))
        }
        let pts = walls.flatMap { [$0.a, $0.b] } + rooms.flatMap(\.poly)
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return Drawing(rooms: rooms, walls: walls, openings: openings, pins: pins,
                       min: PlanVec(xs.min() ?? 0, ys.min() ?? 0), max: PlanVec(xs.max() ?? 1, ys.max() ?? 1))
    }

    private func placed(_ d: [String: Any]) -> Bool {
        (d["placed"] as? Bool ?? false) || d["wallId"] is String || (d["source"] as? String) == "ar"
    }

    private func draw(_ d: Drawing, _ t: Fit, _ ctx: GraphicsContext) {
        for r in d.rooms where r.poly.count >= 3 {
            var path = Path()
            path.addLines(r.poly.map(t.view))
            path.closeSubpath()
            ctx.fill(path, with: .color(DS.Color.accent.opacity(0.07)))
            let xs = r.poly.map(\.x), ys = r.poly.map(\.y)
            let c = t.view(PlanVec((xs.min()! + xs.max()!) / 2, (ys.min()! + ys.max()!) / 2))
            ctx.draw(Text(r.name).font(DS.Font.captionBold).foregroundColor(.secondary), at: c)
        }
        for w in d.walls {
            var p = Path()
            p.move(to: t.view(w.a))
            p.addLine(to: t.view(w.b))
            ctx.stroke(p, with: .color(Color(.label)), style: StrokeStyle(lineWidth: 5, lineCap: .square))
        }
        for o in d.openings {
            var p = Path()
            p.move(to: t.view(o.0))
            p.addLine(to: t.view(o.1))
            ctx.stroke(p, with: .color(Color(.secondarySystemGroupedBackground)), lineWidth: 5)
            ctx.stroke(p, with: .color(Color(.systemGray3)), lineWidth: 1.5)
        }
        for x in d.pins where x.id != highlight {
            let c = t.view(x.pos)
            let dot = Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12))
            ctx.fill(dot, with: .color(x.color))
            ctx.stroke(dot, with: .color(.white), lineWidth: 2)
        }
        if let pin {
            let c = t.view(pin)
            let ring = Path(ellipseIn: CGRect(x: c.x - 15, y: c.y - 15, width: 30, height: 30))
            ctx.fill(ring, with: .color(DS.Color.accent.opacity(0.25)))
            ctx.stroke(ring, with: .color(DS.Color.accent), lineWidth: 3)
        }
    }
}

/// How a photo or reading is named in lists.
enum WalkthroughWords {
    static func title(_ e: WalkthroughEntry) -> String {
        if let v = e.value, e.tag == .reading { return "\(e.reference ? "Dry reference" : "Reading") · \(CaptureCopy.number(v))%" }
        if e.needsNumber { return "Meter photo · no number" }
        if e.tag == .source, !e.cause.isEmpty { return e.cause == "Unknown" ? "Source, cause unknown" : "Source · \(e.cause)" }
        return e.tag == .overview ? "Photo" : e.tag.caption
    }

    static func detail(_ e: WalkthroughEntry) -> String {
        var out = [e.room]
        if e.tag == .reading {
            out.append(CaptureCopy.materialName(e.material))
            if let h = e.heightM { out.append("about \(Int((h * 1000).rounded())) mm up") }
        }
        out.append(e.note)
        return out.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
