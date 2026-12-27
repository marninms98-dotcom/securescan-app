//
//  JobReadiness.swift
//  SecureScan
//
//  "Finish job": what the office needs from the visit to write the report and
//  the quote (docs/RESTORATION-REPORT.md), checked while the person is still on
//  site and can fix it. And whether the job has really reached SecureSuite
//  since it was sent. Pure functions, unit tested.
//

import Foundation

enum JobReadiness {

    enum Kind: String, CaseIterable { case link, rooms, readings, numbers, place, source, photos, voice, reference, equipment }
    enum State: Equatable {
        case ok
        /// The report can't be written properly without it.
        case missing
        /// Worth having; the report copes without.
        case advice
    }

    struct Item: Identifiable, Equatable {
        var kind: Kind
        var state: State
        var title: String
        var detail: String
        var id: String { kind.rawValue }
    }

    /// Wet wall, source, other side: the three marked-up photos of the report.
    static let photosWanted = 3

    /// `linked` nil = this build has no SecureSuite, so there is nothing to link.
    static func check(plan: [String: Any]?, linked: Bool?, voiceWaiting: Int = 0) -> [Item] {
        let doc = plan ?? [:]
        let markup = doc["markup"] as? [String: Any] ?? [:]
        let readings = markup["readings"] as? [[String: Any]] ?? []
        let sources = markup["sources"] as? [[String: Any]] ?? []
        let entries = WalkthroughLog.entries(doc)
        var out: [Item] = []

        if let linked {
            out.append(linked ? Item(kind: .link, state: .ok, title: "Linked to its SecureSuite job", detail: "")
                              : Item(kind: .link, state: .missing, title: "Link the SecureSuite job", detail: "So the office knows which job this is"))
        }
        let rooms = (doc["rooms"] as? [Any])?.count ?? 0
        out.append(rooms > 0 ? Item(kind: .rooms, state: .ok, title: count(rooms, "room") + " on the plan", detail: "")
                             : Item(kind: .rooms, state: .missing, title: "Add the rooms", detail: "Name and rough size is enough"))

        let numbered = readings.filter { ($0["kind"] as? String ?? "reading") == "reading" && PlanDocument.number($0["value"]) != nil }
        let wall = numbered.filter { ($0["reference"] as? Bool) != true }
        out.append(!wall.isEmpty ? Item(kind: .readings, state: .ok, title: count(wall.count, "meter reading"), detail: "")
                                 : Item(kind: .readings, state: .missing, title: "Take a meter reading", detail: "The report needs at least one"))
        let waiting = entries.filter(\.needsNumber).count
        if waiting > 0 {
            out.append(Item(kind: .numbers, state: .missing, title: count(waiting, "meter photo") + " without a number", detail: "Type what the meter showed"))
        }
        let loose = rooms > 0 ? WalkthroughLog.unplaced(doc).count : 0
        if loose > 0 {
            out.append(Item(kind: .place, state: .missing, title: count(loose, "photo") + " not on the plan yet", detail: "One tap each"))
        }
        out.append(!sources.isEmpty ? Item(kind: .source, state: .ok, title: "Water source marked", detail: "")
                                    : Item(kind: .source, state: .missing, title: "Mark the water source", detail: "Suspected is fine"))
        let wide = entries.filter { $0.tag != .reading && $0.tag != .builderPlan }.count
        out.append(wide >= photosWanted ? Item(kind: .photos, state: .ok, title: "\(wide) photos of the damage", detail: "")
                                        : Item(kind: .photos, state: .missing, title: "\(wide) of \(photosWanted) photos",
                                               detail: "The wet wall, the source and the other side"))

        let notes = (markup["notes"] as? [[String: Any]] ?? []).filter { !(($0["text"] as? String) ?? "").isEmpty }.count
        if voiceWaiting > 0 {
            out.append(Item(kind: .voice, state: .advice, title: "Voice notes still being typed up", detail: "The recording is saved either way"))
        } else {
            out.append(notes > 0 ? Item(kind: .voice, state: .ok, title: "Voice notes saved", detail: "")
                                 : Item(kind: .voice, state: .advice, title: "No voice notes", detail: "Say what happened and what comes out"))
        }
        out.append(numbered.contains { ($0["reference"] as? Bool) == true }
                   ? Item(kind: .reference, state: .ok, title: "Dry reference taken", detail: "")
                   : Item(kind: .reference, state: .advice, title: "No dry reference reading", detail: "One reading on a dry wall to compare with"))
        let gear = (markup["equipment"] as? [Any])?.count ?? 0
        out.append(gear > 0 ? Item(kind: .equipment, state: .ok, title: count(gear, "drying unit") + " marked", detail: "")
                            : Item(kind: .equipment, state: .advice, title: "No drying gear marked", detail: "The quote is priced from it"))
        return out
    }

    /// Fix-first order: what is missing, then what is worth having, then what is done.
    static func ordered(_ items: [Item]) -> [Item] {
        items.filter { $0.state == .missing } + items.filter { $0.state == .advice } + items.filter { $0.state == .ok }
    }

    static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    // MARK: Sent?

    enum Sent: Equatable {
        case notSent
        case sending(String?)
        /// Everything up to the moment it was sent is on SecureSuite.
        case sent(Date)
        case waiting(String)
        case failed(String)
    }

    static func sent(submittedAt: Date?, status: SyncStatus) -> Sent {
        guard let submittedAt else { return .notSent }
        switch status {
        case .synced(let d?) where d.timeIntervalSince(submittedAt) > -1: return .sent(d)
        case .synced, .pending, .waitingForClose: return .sending(nil)
        case .syncing(let t): return .sending(t)
        case .offline: return .waiting("Saved on this iPhone. It goes up when you're back online.")
        case .signedOut: return .waiting("Saved on this iPhone. Sign in to SecureSuite to send it.")
        case .off: return .waiting("Saved on this iPhone. SecureSuite isn't set up in this version.")
        case .archived: return .failed("This job is archived on SecureSuite, so changes aren't sent.")
        case .removed: return .failed("This job was removed from SecureSuite, so changes aren't sent.")
        case .error(let why): return .failed(why)
        }
    }
}
