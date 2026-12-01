//
//  SyncPlanSanitizer.swift
//  SecureScan
//
//  Pure helpers for SecureSuite sync:
//    1. Strip inline base64 photo data URLs from plan.json before uploading to
//       public.scan_jobs.plan (keeping relative storage paths like "photos/<id>.jpg"
//       so 30-photo jobs don't blow PostgREST's JSONB payload limit).
//    2. Re-hydrate relative photo paths back to data URLs on another phone when
//       the local JPEG file is present.
//    3. Parse trade-safe ops-api responses (my_jobs -> [SecureSuiteJob],
//       trade_job_detail -> SecureSuiteJobScope) so trade accounts like Jean
//       see assigned jobs and price-free Scope of Works even when PostgREST
//       RLS restricts direct reads on public.jobs.
//  Foundation only; compiled into SecureScanTests.
//

import Foundation

/// Price-free job scope summary shown to field staff inside SecureScan.
struct SecureSuiteJobScope: Equatable {
    var jobID: String
    var jobNumber: String
    var clientName: String
    var clientPhone: String
    var siteAddress: String
    var builderRef: String
    var summary: String
    var scopeItems: [String]
}

/// Incoming `securescan://job?job_id=...&job_number=...&address=...&client=...` deep link
/// from the SecureWorks Trade / Crew App (works immediately on TestFlight builds).
struct DeepLinkJob: Equatable {
    var jobID: String
    var jobNumber: String
    var address: String
    var clientName: String
}

enum SyncPlanSanitizer {

    /// Parses `securescan://job?job_id=<uuid>&job_number=SWRESTO-...&address=...&client=...`.
    static func parseDeepLink(_ url: URL) -> DeepLinkJob? {
        guard url.scheme?.lowercased() == "securescan" else { return nil }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = comps.queryItems ?? []
        func q(_ keys: String...) -> String {
            for k in keys {
                if let v = items.first(where: { $0.name.lowercased() == k })?.value {
                    let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { return t }
                }
            }
            return ""
        }
        let rawID = q("job_id", "jobid", "id")
        let pathID = url.pathComponents.last(where: { UUID(uuidString: $0) != nil }) ?? ""
        let id = UUID(uuidString: rawID) != nil ? rawID.lowercased() : (UUID(uuidString: pathID) != nil ? pathID.lowercased() : "")
        let number = q("job_number", "jobnumber", "number", "ref")
        let address = q("address", "site_address", "site")
        let client = q("client", "client_name")
        guard !id.isEmpty || !address.isEmpty || !number.isEmpty else { return nil }
        return DeepLinkJob(jobID: id, jobNumber: number, address: address, clientName: client)
    }

    /// Replaces inline `data:image/...;base64,...` strings in `plan` with relative
    /// storage paths (`photos/<id>.jpg`) before PATCHing `public.scan_jobs.plan`.
    /// Keeps every other field untouched.
    static func stripInlinePhotos(_ plan: [String: Any]) -> [String: Any] {
        var out = plan
        guard var markup = out["markup"] as? [String: Any] else { return out }

        if let readings = markup["readings"] as? [[String: Any]] {
            markup["readings"] = readings.map { sanitizeItem($0, fallbackPrefix: "photos") }
        }
        if let sources = markup["sources"] as? [[String: Any]] {
            markup["sources"] = sources.map { sanitizeItem($0, fallbackPrefix: "photos") }
        }
        if let removals = markup["removals"] as? [[String: Any]] {
            markup["removals"] = removals.map { rem -> [String: Any] in
                var r = sanitizeItem(rem, fallbackPrefix: "photos")
                if let photos = r["photos"] as? [[String: Any]] {
                    let remID = (r["id"] as? String) ?? ""
                    r["photos"] = photos.enumerated().map { idx, entry in
                        sanitizePhotoEntry(entry, defaultID: remID.isEmpty ? nil : "\(remID)-\(idx + 1)")
                    }
                }
                return r
            }
        }
        if let photoMarkups = markup["photoMarkups"] as? [[String: Any]] {
            markup["photoMarkups"] = photoMarkups.map { sanitizeItem($0, fallbackPrefix: "photos") }
        }
        out["markup"] = markup
        return out
    }

    private static func sanitizeItem(_ item: [String: Any], fallbackPrefix: String) -> [String: Any] {
        var d = item
        let id = (d["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitFile = (d["photoFile"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let photo = d["photo"] as? String, isDataImageURL(photo) {
            if let f = explicitFile, !f.isEmpty {
                d["photo"] = f
            } else if let id, !id.isEmpty {
                d["photo"] = "\(fallbackPrefix)/\(id).jpg"
            } else {
                d["photo"] = NSNull()
            }
        }
        if let history = d["history"] as? [[String: Any]] {
            d["history"] = history.enumerated().map { idx, entry in
                sanitizePhotoEntry(entry, defaultID: id.map { "\($0)-h\(idx + 1)" })
            }
        }
        return d
    }

    private static func sanitizePhotoEntry(_ entry: [String: Any], defaultID: String?) -> [String: Any] {
        var d = entry
        let explicitFile = (d["photoFile"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let photo = d["photo"] as? String, isDataImageURL(photo) {
            if let f = explicitFile, !f.isEmpty {
                d["photo"] = f
            } else if let defaultID, !defaultID.isEmpty {
                d["photo"] = "photos/\(defaultID).jpg"
            } else {
                d["photo"] = NSNull()
            }
        }
        return d
    }

    /// Re-hydrates relative `"photos/..."` strings back to `data:image/jpeg;base64,...`
    /// using `loadDataURL(relativePath)` so `web/editor.html` renders thumbnails on phones
    /// that downloaded the job from SecureSuite.
    static func rehydrateInlinePhotos(_ plan: [String: Any], loadDataURL: (String) -> String?) -> [String: Any] {
        var out = plan
        guard var markup = out["markup"] as? [String: Any] else { return out }

        func hydratePhoto(_ val: Any?) -> Any? {
            guard let s = val as? String, s.hasPrefix("photos/") else { return val }
            return loadDataURL(s) ?? s
        }

        if let readings = markup["readings"] as? [[String: Any]] {
            markup["readings"] = readings.map { item -> [String: Any] in
                var d = item
                if let h = hydratePhoto(d["photo"]) { d["photo"] = h }
                if let hist = d["history"] as? [[String: Any]] {
                    d["history"] = hist.map { e in
                        var c = e
                        if let h = hydratePhoto(c["photo"]) { c["photo"] = h }
                        return c
                    }
                }
                return d
            }
        }
        if let sources = markup["sources"] as? [[String: Any]] {
            markup["sources"] = sources.map { item -> [String: Any] in
                var d = item
                if let h = hydratePhoto(d["photo"]) { d["photo"] = h }
                return d
            }
        }
        if let removals = markup["removals"] as? [[String: Any]] {
            markup["removals"] = removals.map { item -> [String: Any] in
                var d = item
                if let h = hydratePhoto(d["photo"]) { d["photo"] = h }
                if let photos = d["photos"] as? [[String: Any]] {
                    d["photos"] = photos.map { e in
                        var c = e
                        if let h = hydratePhoto(c["photo"]) { c["photo"] = h }
                        return c
                    }
                }
                return d
            }
        }
        if let photoMarkups = markup["photoMarkups"] as? [[String: Any]] {
            markup["photoMarkups"] = photoMarkups.map { item -> [String: Any] in
                var d = item
                if let h = hydratePhoto(d["photo"]) { d["photo"] = h }
                return d
            }
        }
        out["markup"] = markup
        return out
    }

    static func isDataImageURL(_ s: String) -> Bool {
        s.lowercased().hasPrefix("data:image/")
    }

    // MARK: - ops-api trade fallbacks

    /// Parses `GET /functions/v1/ops-api?action=my_jobs` into `[SecureSuiteJob]`.
    /// Handles both `{ assignments: [{ job: {...} }] }` and `{ jobs: [{...}] }` shapes.
    static func parseOpsApiMyJobs(_ json: Any?) -> [SecureSuiteJob] {
        guard let root = json as? [String: Any] else { return [] }
        var seen = Set<String>()
        var out: [SecureSuiteJob] = []

        func ingest(_ raw: [String: Any]) {
            let candidate = (raw["job"] as? [String: Any]) ?? (raw["jobs"] as? [String: Any]) ?? raw
            guard let job = SecureSuiteJob.from(candidate), seen.insert(job.id).inserted else { return }
            out.append(job)
        }

        if let assignments = root["assignments"] as? [[String: Any]] {
            for a in assignments { ingest(a) }
        }
        if let jobs = root["jobs"] as? [[String: Any]] {
            for j in jobs { ingest(j) }
        }
        if let pool = root["pool_jobs"] as? [[String: Any]] {
            for j in pool { ingest(j) }
        }
        return JobPickerFilter.sortRecentFirst(out)
    }

    /// Parses `GET /functions/v1/ops-api?action=trade_job_detail&jobId=<uuid>` into a
    /// price-free `SecureSuiteJobScope` for display inside SecureScan.
    static func parseOpsApiJobScope(_ json: Any?) -> SecureSuiteJobScope? {
        guard let root = json as? [String: Any] else { return nil }
        let job = (root["job"] as? [String: Any]) ?? root
        guard let id = SyncJSON.string(job["id"]) else { return nil }

        let jobNumber = SyncJSON.string(job["job_number"]) ?? ""
        let clientName = (job["client_name"] as? String) ?? ""
        let clientPhone = (job["client_phone"] as? String) ?? ""
        let addr = (job["site_address"] as? String) ?? ""
        let suburb = (job["site_suburb"] as? String) ?? ""
        let siteAddress: String
        if suburb.isEmpty || addr.localizedCaseInsensitiveContains(suburb) {
            siteAddress = addr.isEmpty ? suburb : addr
        } else {
            siteAddress = addr.isEmpty ? suburb : "\(addr), \(suburb)"
        }

        let meta = (job["metadata"] as? [String: Any]) ?? [:]
        let builderRef = (meta["builder_reference"] as? String)
            ?? (meta["claim_reference"] as? String)
            ?? (job["builder_reference"] as? String)
            ?? ""

        // Prefer structured work order layout returned by trade_job_detail (#1725 / #1729),
        // falling back to plain builder email text / notes, never showing dollar figures.
        var summary = ""
        var items: [String] = []

        if let brief = (root["work_order_brief"] as? [String: Any]) ?? (job["work_order_brief"] as? [String: Any]) {
            if let s = brief["summary"] as? String, !s.isEmpty { summary = stripPrices(s) }
            if let rawItems = brief["items"] as? [[String: Any]] {
                for it in rawItems {
                    let title = (it["title"] as? String) ?? (it["description"] as? String) ?? ""
                    let steps = (it["steps"] as? [String]) ?? []
                    let line = ([title] + steps).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }.joined(separator: " — ")
                    if !line.isEmpty { items.append(stripPrices(line)) }
                }
            } else if let rawLines = brief["items"] as? [String] {
                items.append(contentsOf: rawLines.map(stripPrices).filter { !$0.isEmpty })
            }
            if summary.isEmpty, let plain = brief["text"] as? String, !plain.isEmpty {
                summary = stripPrices(plain)
            }
        }

        if summary.isEmpty, let tradeText = meta["builder_email_text_for_trade"] as? String, !tradeText.isEmpty {
            summary = stripPrices(tradeText)
        }
        if summary.isEmpty, let notes = job["notes"] as? String, !notes.isEmpty {
            summary = stripPrices(notes)
        }

        return SecureSuiteJobScope(
            jobID: id.lowercased(),
            jobNumber: jobNumber,
            clientName: clientName,
            clientPhone: clientPhone,
            siteAddress: siteAddress,
            builderRef: builderRef,
            summary: summary,
            scopeItems: items
        )
    }

    /// Belt-and-suspenders guard so client dollar figures never appear on trade screens.
    static func stripPrices(_ text: String) -> String {
        guard let rx = try? NSRegularExpression(pattern: #"\$\s?[0-9][0-9,]*(?:\.[0-9]{1,2})?"#) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return rx.stringByReplacingMatches(in: text, range: range, withTemplate: "[amount hidden]")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
