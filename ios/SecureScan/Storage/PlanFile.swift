//
//  PlanFile.swift
//  SecureScan
//
//  Read-change-write of plan.json as one step on its one writer queue
//  (MoistureJob.planIO), so a photo being saved, a voice note being
//  transcribed, the plan editor and the moisture model never overwrite each
//  other's change. Use this instead of reading and writing plan.json by hand.
//

import Foundation

enum PlanFile {

    /// Off the main thread, after every write queued before it.
    static func read(_ folder: JobFolder) async -> [String: Any]? {
        await withCheckedContinuation { (c: CheckedContinuation<[String: Any]?, Never>) in
            MoistureJob.planIO.async { c.resume(returning: load(folder)) }
        }
    }

    /// Changes the document on disk; returns what was saved (nil when it could not be).
    /// Changes run in the order they were asked for.
    static func update(_ folder: JobFolder, orCreate make: (() -> [String: Any])? = nil,
                       _ change: @escaping ([String: Any]) -> [String: Any]) async -> [String: Any]? {
        await withCheckedContinuation { (c: CheckedContinuation<[String: Any]?, Never>) in
            MoistureJob.planIO.async {
                guard let doc = load(folder) ?? make?() else { c.resume(returning: nil); return }
                let out = change(doc)
                guard let clean = PlanDocument.sanitised(out) as? [String: Any],
                      let data = try? PlanDocument.data(clean),
                      (try? data.write(to: folder.planURL, options: .atomic)) != nil else { c.resume(returning: nil); return }
                c.resume(returning: clean)
            }
        }
    }

    /// The same, for callers that can't wait asynchronously. Never call it on planIO.
    @discardableResult
    static func updateNow(_ folder: JobFolder, _ change: ([String: Any]) -> [String: Any]?) -> Bool {
        MoistureJob.planIO.sync {
            guard let doc = load(folder), let out = change(doc),
                  let clean = PlanDocument.sanitised(out) as? [String: Any],
                  let data = try? PlanDocument.data(clean) else { return false }
            return (try? data.write(to: folder.planURL, options: .atomic)) != nil
        }
    }

    private static func load(_ folder: JobFolder) -> [String: Any]? {
        (try? Data(contentsOf: folder.planURL)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }
}
