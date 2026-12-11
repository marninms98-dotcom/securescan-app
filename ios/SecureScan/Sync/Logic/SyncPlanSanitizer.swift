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
        let host = url.host?.lowercased() ?? ""
        let firstPath = url.pathComponents.dropFirst().first?.lowercased() ?? ""
        guard host == "job" || (host.isEmpty && firstPath == "job") else { return nil }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = comps.queryItems ?? []
        func sanitize(_ raw: String, limit: Int) -> String {
            let cleaned = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
            let trimmed = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count > limit ? String(trimmed.prefix(limit)) : trimmed
        }
        func q(_ limit: Int, _ keys: String...) -> String {
            for k in keys {
                if let v = items.first(where: { $0.name.lowercased() == k })?.value {
                    let t = sanitize(v, limit: limit)
                    if !t.isEmpty { return t }
                }
            }
            return ""
        }
        let rawID = q(64, "job_id", "jobid", "id")
        let pathID = url.pathComponents.last(where: { UUID(uuidString: $0) != nil }) ?? ""
        let id = UUID(uuidString: rawID) != nil ? rawID.lowercased() : (UUID(uuidString: pathID) != nil ? pathID.lowercased() : "")
        let number = q(64, "job_number", "jobnumber", "number", "ref")
        let address = q(240, "address", "site_address", "site")
        let client = q(120, "client", "client_name")
        guard !id.isEmpty || !address.isEmpty || !number.isEmpty else { return nil }
        return DeepLinkJob(jobID: id, jobNumber: number, address: address, clientName: client)
    }

    /// Replaces inline `data:image/...;base64,...` strings in `plan` with relative
    /// storage paths (`photos/<id>.jpg`) before PATCHing `public.scan_jobs.plan`.
    /// Keeps every other field untouched.
    static func stripInlinePhotos(_ plan: [String: Any]) -> [String: Any] {
        materializeAndStripInlinePhotos(plan, fileExists: nil, writeFile: nil)
    }

    /// Materializes every inline `data:image/...;base64,...` payload in `plan` to a
    /// real file under `photos/` (via `writeFile`) before replacing the data URL with
    /// the relative path. Uses content-hashed filenames when a file at the default
    /// path already exists with different bytes (or for multi-visit history / removal
    /// photos / brand logo) so Visit 2+ photos never overwrite Visit 1's photo and
    /// never fabricate a missing path on disk.
    static func materializeAndStripInlinePhotos(
        _ plan: [String: Any],
        fileExists: ((String) -> Bool)?,
        writeFile: ((String, Data) -> Bool)?
    ) -> [String: Any] {
        var out = plan
        guard var markup = out["markup"] as? [String: Any] else { return out }

        if let readings = markup["readings"] as? [[String: Any]] {
            markup["readings"] = readings.map { sanitizeItem($0, fallbackPrefix: "photos", fileExists: fileExists, writeFile: writeFile) }
        }
        if let sources = markup["sources"] as? [[String: Any]] {
            markup["sources"] = sources.map { sanitizeItem($0, fallbackPrefix: "photos", fileExists: fileExists, writeFile: writeFile) }
        }
        if let removals = markup["removals"] as? [[String: Any]] {
            markup["removals"] = removals.map { rem -> [String: Any] in
                var r = sanitizeItem(rem, fallbackPrefix: "photos", fileExists: fileExists, writeFile: writeFile)
                if let photos = r["photos"] as? [[String: Any]] {
                    let remID = (r["id"] as? String) ?? ""
                    r["photos"] = photos.enumerated().map { idx, entry in
                        sanitizePhotoEntry(entry, defaultID: remID.isEmpty ? nil : "\(remID)-\(idx + 1)",
                                           fileExists: fileExists, writeFile: writeFile)
                    }
                }
                return r
            }
        }
        if let photoMarkups = markup["photoMarkups"] as? [[String: Any]] {
            markup["photoMarkups"] = photoMarkups.map { sanitizeItem($0, fallbackPrefix: "photos", fileExists: fileExists, writeFile: writeFile) }
        }
        // Setup visit (editor v1.8): each unit's in-place photos, the arrival
        // photos and the equipment sign-off's signature.
        if let equipment = markup["equipment"] as? [[String: Any]] {
            markup["equipment"] = equipment.map { eq -> [String: Any] in
                var e = eq
                if let photos = e["photos"] as? [[String: Any]] {
                    let eqID = (e["id"] as? String) ?? ""
                    e["photos"] = photos.enumerated().map { idx, entry in
                        sanitizePhotoEntry(entry, defaultID: eqID.isEmpty ? nil : "equip-\(eqID)-\(idx + 1)",
                                           fileExists: fileExists, writeFile: writeFile)
                    }
                }
                return e
            }
        }
        if var setup = markup["setup"] as? [String: Any] {
            if let arrival = setup["arrival"] as? [[String: Any]] {
                setup["arrival"] = arrival.enumerated().map { idx, entry in
                    let aid = (entry["id"] as? String) ?? ""
                    return sanitizePhotoEntry(entry, defaultID: aid.isEmpty ? "setup-arrival-\(idx + 1)" : "setup-\(aid)",
                                              fileExists: fileExists, writeFile: writeFile)
                }
            }
            if var signoff = setup["signoff"] as? [String: Any],
               let sig = signoff["signature"] as? [String: Any] {
                signoff["signature"] = sanitizePhotoEntry(sig, defaultID: "setup-signature",
                                                          fileExists: fileExists, writeFile: writeFile)
                setup["signoff"] = signoff
            }
            markup["setup"] = setup
        }
        // Completion visit (editor v1.10): the finished-work photos and the
        // client's signature. (Collection photos live on the equipment above.)
        if var completion = markup["completion"] as? [String: Any] {
            if let photos = completion["photos"] as? [[String: Any]] {
                completion["photos"] = photos.enumerated().map { idx, entry in
                    let pid = (entry["id"] as? String) ?? ""
                    return sanitizePhotoEntry(entry, defaultID: pid.isEmpty ? "completion-photo-\(idx + 1)" : "completion-\(pid)",
                                              fileExists: fileExists, writeFile: writeFile)
                }
            }
            if var signoff = completion["signoff"] as? [String: Any],
               let sig = signoff["signature"] as? [String: Any] {
                signoff["signature"] = sanitizePhotoEntry(sig, defaultID: "completion-signature",
                                                          fileExists: fileExists, writeFile: writeFile)
                completion["signoff"] = signoff
            }
            markup["completion"] = completion
        }
        if var brand = markup["brand"] as? [String: Any],
           let logo = brand["logo"] as? String, isDataImageURL(logo) {
            if let rel = resolvePhotoPath(dataURL: logo, explicitFile: brand["logoFile"] as? String,
                                          fallbackID: "brand-logo", fallbackPrefix: "photos",
                                          contentHashSuffix: writeFile != nil,
                                          fileExists: fileExists, writeFile: writeFile) {
                brand["logo"] = rel
                brand["logoFile"] = rel
            }
            markup["brand"] = brand
        }
        out["markup"] = markup
        return out
    }

    private static func sanitizeItem(
        _ item: [String: Any],
        fallbackPrefix: String,
        fileExists: ((String) -> Bool)?,
        writeFile: ((String, Data) -> Bool)?
    ) -> [String: Any] {
        var d = item
        let id = (d["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitFile = (d["photoFile"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var historyFilesByDataURL: [String: String] = [:]

        if let history = d["history"] as? [[String: Any]] {
            d["history"] = history.enumerated().map { idx, entry in
                let rawPhoto = entry["photo"] as? String
                let visitTag = (entry["visit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let defaultID = id.map { base in
                    if let v = visitTag, !v.isEmpty, writeFile != nil { return "\(base)-\(v)" }
                    return "\(base)-h\(idx + 1)"
                }
                let updated = sanitizePhotoEntry(entry, defaultID: defaultID,
                                                 fileExists: fileExists, writeFile: writeFile)
                if let rawPhoto, isDataImageURL(rawPhoto), let rel = updated["photo"] as? String {
                    historyFilesByDataURL[rawPhoto] = rel
                }
                return updated
            }
        }

        if let photo = d["photo"] as? String, isDataImageURL(photo) {
            // If this top-level photo mirrors a history entry we just materialized, reuse that exact file
            // so Visit 2's mirrored top-level photo never points at Visit 1's file.
            if let matched = historyFilesByDataURL[photo] {
                d["photo"] = matched
                d["photoFile"] = matched
            } else if let rel = resolvePhotoPath(dataURL: photo, explicitFile: explicitFile,
                                                 fallbackID: id, fallbackPrefix: fallbackPrefix,
                                                 contentHashSuffix: false,
                                                 fileExists: fileExists, writeFile: writeFile) {
                d["photo"] = rel
                if writeFile != nil { d["photoFile"] = rel }
            } else {
                d["photo"] = NSNull()
            }
        }
        return d
    }

    private static func sanitizePhotoEntry(
        _ entry: [String: Any],
        defaultID: String?,
        fileExists: ((String) -> Bool)?,
        writeFile: ((String, Data) -> Bool)?
    ) -> [String: Any] {
        var d = entry
        let explicitFile = (d["photoFile"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let photo = d["photo"] as? String, isDataImageURL(photo) {
            if let rel = resolvePhotoPath(dataURL: photo, explicitFile: explicitFile,
                                          fallbackID: defaultID, fallbackPrefix: "photos",
                                          contentHashSuffix: false,
                                          fileExists: fileExists, writeFile: writeFile) {
                d["photo"] = rel
                if writeFile != nil { d["photoFile"] = rel }
            } else {
                d["photo"] = NSNull()
            }
        }
        return d
    }

    private static func resolvePhotoPath(
        dataURL: String,
        explicitFile: String?,
        fallbackID: String?,
        fallbackPrefix: String,
        contentHashSuffix: Bool,
        fileExists: ((String) -> Bool)?,
        writeFile: ((String, Data) -> Bool)?
    ) -> String? {
        let parsed = decodeDataImageURL(dataURL)
        let ext = parsed?.ext ?? "jpg"

        // Pure string-only strip (used by callers without disk access)
        guard let writeFile else {
            if let f = explicitFile, !f.isEmpty { return f }
            if let id = fallbackID, !id.isEmpty { return "\(fallbackPrefix)/\(id).\(ext)" }
            return nil
        }

        // Disk-backed materialization: ensure the referenced file genuinely exists on disk.
        let safeID = (fallbackID ?? "").replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        if let f = explicitFile, !f.isEmpty, let norm = SyncPaths.normalise(f), SyncPaths.isSyncable(norm) {
            if fileExists?(norm) == true { return norm }
            if let bytes = parsed?.data, writeFile(norm, bytes) { return norm }
        }
        guard let bytes = parsed?.data, !bytes.isEmpty else {
            if let f = explicitFile, !f.isEmpty, fileExists?(f) == true { return f }
            if !safeID.isEmpty {
                let candidate = "\(fallbackPrefix)/\(safeID).\(ext)"
                if fileExists?(candidate) == true { return candidate }
            }
            return nil
        }
        let hash8 = String(SyncHash.sha256(bytes).prefix(8))
        let base = safeID.isEmpty ? "img-\(hash8)" : safeID
        let defaultPath = "\(fallbackPrefix)/\(base).\(ext)"
        let hashedPath = "\(fallbackPrefix)/\(base)-\(hash8).\(ext)"

        let target: String
        if contentHashSuffix {
            target = hashedPath
        } else if fileExists?(defaultPath) == true {
            // Preserve existing file (e.g., Visit 1 photo) if we're writing different bytes;
            // content-addressed path avoids overwriting or pointing to a stale image.
            target = hashedPath
        } else {
            target = defaultPath
        }
        if fileExists?(target) == true { return target }
        return writeFile(target, bytes) ? target : nil
    }

    static func decodeDataImageURL(_ s: String) -> (ext: String, data: Data)? {
        guard isDataImageURL(s), let comma = s.firstIndex(of: ",") else { return nil }
        let header = s[..<comma].lowercased()
        guard header.contains(";base64") else { return nil }
        let b64 = String(s[s.index(after: comma)...])
        guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !data.isEmpty else { return nil }
        let ext: String
        if header.contains("image/png") { ext = "png" }
        else if header.contains("image/webp") { ext = "webp" }
        else { ext = "jpg" }
        return (ext, data)
    }

    /// Re-hydrates relative `"photos/..."` strings back to `data:image/jpeg;base64,...`
    /// using `loadDataURL(relativePath)` so `web/editor.html` renders thumbnails on phones
    /// that downloaded the job from SecureSuite.
    static func rehydrateInlinePhotos(_ plan: [String: Any], loadDataURL: (String) -> String?) -> [String: Any] {
        var out = plan
        guard var markup = out["markup"] as? [String: Any] else { return out }

        func hydratePhoto(_ val: Any?) -> Any? {
            guard let s = val as? String, !isDataImageURL(s),
                  let norm = SyncPaths.normalise(s), norm.hasPrefix("photos/") else { return val }
            return loadDataURL(norm) ?? s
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
        func hydrateEntries(_ list: Any?) -> Any? {
            guard let entries = list as? [[String: Any]] else { return list }
            return entries.map { e -> [String: Any] in
                var c = e
                if let h = hydratePhoto(c["photo"]) { c["photo"] = h }
                return c
            }
        }
        if let equipment = markup["equipment"] as? [[String: Any]] {
            markup["equipment"] = equipment.map { item -> [String: Any] in
                var d = item
                if d["photos"] != nil { d["photos"] = hydrateEntries(d["photos"]) }
                return d
            }
        }
        if var setup = markup["setup"] as? [String: Any] {
            if setup["arrival"] != nil { setup["arrival"] = hydrateEntries(setup["arrival"]) }
            if var signoff = setup["signoff"] as? [String: Any], var sig = signoff["signature"] as? [String: Any] {
                if let h = hydratePhoto(sig["photo"]) { sig["photo"] = h }
                signoff["signature"] = sig
                setup["signoff"] = signoff
            }
            markup["setup"] = setup
        }
        if var completion = markup["completion"] as? [String: Any] {
            if completion["photos"] != nil { completion["photos"] = hydrateEntries(completion["photos"]) }
            if var signoff = completion["signoff"] as? [String: Any], var sig = signoff["signature"] as? [String: Any] {
                if let h = hydratePhoto(sig["photo"]) { sig["photo"] = h }
                signoff["signature"] = sig
                completion["signoff"] = signoff
            }
            markup["completion"] = completion
        }
        if var brand = markup["brand"] as? [String: Any], let h = hydratePhoto(brand["logo"]) {
            brand["logo"] = h
            markup["brand"] = brand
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
        let patterns = [
            #"(?:AUD|A\$|\$)\s?(?:[0-9][0-9,]*(?:\.[0-9]{1,2})?|\.[0-9]{1,2})\s?[kKmM]?\b"#,
            #"\b[0-9][0-9,]*(?:\.[0-9]{1,2})?\s*(?:ex|inc|excl\.?|incl\.?|\+)\s*GST\b"#
        ]
        var result = text
        for pattern in patterns {
            if let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(result.startIndex..., in: result)
                result = rx.stringByReplacingMatches(in: result, range: range, withTemplate: "[amount hidden]")
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
