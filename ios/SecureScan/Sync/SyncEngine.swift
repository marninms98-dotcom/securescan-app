//
//  SyncEngine.swift
//  SecureScan
//
//  Moves jobs between this phone and SecureSuite (docs/SYNC.md):
//
//    public.scan_jobs   one row per job (id = the app's job id): title,
//                       site_address, job_id (the linked SecureSuite job),
//                       plan (plan.json), files (the manifest), revision
//    storage scan-files <org_id>/<job id>/<path in the job folder>
//
//  One job sync:
//    1. read the row (no plan). None yet: create it (SecureSuite fills
//       org_id), then go round again.
//    2. if the row's revision moved since this phone last synced, take what
//       the other phones did first: files new or changed there are
//       downloaded, files changed on both sides are merged (JSON logs) or
//       kept side by side, and the plan is taken (nothing changed here) or
//       merged item by item with this phone's plan kept as
//       plan.conflict-<stamp>.json. Never while the job is open on screen.
//    3. upload the files whose sha256 differs from the row's manifest (small
//       first; each finished upload is remembered, so a sync cut off half way
//       carries on where it stopped).
//    4. write the row (plan, files, link, title) only if the revision is
//       still the one read in 1 (`revision=eq.N`); if another phone wrote in
//       between, go round again.
//  Nothing here ever deletes a row or a stored file.
//

import Foundation

struct SyncOutcome {
    var status: SyncStatus
    var changedLocally = false
}

private let secureSuiteJobColumns = "id,job_number,status,type,client_name,site_address,site_suburb,created_at"

actor SyncEngine {
    static let shared = SyncEngine()

    private var inFlight = Set<UUID>()

    // MARK: Token

    /// Runs `body` with a valid access token; after a 401 refreshes once and tries again.
    private func withToken<T>(_ client: SupabaseClient, _ body: (String) async throws -> T) async throws -> T {
        let token = try await SyncAuth.shared.validToken(client: client)
        do {
            return try await body(token)
        } catch SyncError.http(let code, _) where code == 401 {
            let again = try await SyncAuth.shared.forceRefresh(client: client, failedToken: token)
            return try await body(again)
        }
    }

    // MARK: Serialized plan.json I/O

    private func readPlanData(_ url: URL) async -> Data? {
        await withCheckedContinuation { c in
            MoistureJob.planIO.async { c.resume(returning: try? Data(contentsOf: url)) }
        }
    }

    private func writePlanData(_ data: Data, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            MoistureJob.planIO.async {
                do {
                    try data.write(to: url, options: .atomic)
                    c.resume()
                } catch {
                    c.resume(throwing: error)
                }
            }
        }
    }

    /// Materializes inline base64 images from `plan` into real files under `folder/photos/`
    /// before stripping them for the JSONB `scan_jobs.plan` column.
    private func preparePlanForCloud(_ plan: [String: Any], folder: JobFolder) -> [String: Any] {
        let fm = FileManager.default
        return SyncPlanSanitizer.materializeAndStripInlinePhotos(
            plan,
            fileExists: { rel in
                guard let norm = SyncPaths.normalise(rel), SyncPaths.isSyncable(norm) else { return false }
                return fm.fileExists(atPath: folder.url.appendingPathComponent(norm).path)
            },
            writeFile: { rel, data in
                guard let norm = SyncPaths.normalise(rel), SyncPaths.isSyncable(norm) else { return false }
                let dest = folder.url.appendingPathComponent(norm)
                do {
                    try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: dest, options: .atomic)
                    return true
                } catch {
                    return false
                }
            }
        )
    }

    // MARK: Who and what

    func profile(client: SupabaseClient) async throws -> SyncProfile {
        guard let s = await SyncAuth.shared.current() else { throw SyncError.notSignedIn }
        let uid = s.userID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard UUID(uuidString: uid) != nil else { throw SyncError.badResponse }
        let rows = try await withToken(client) { t in
            try await client.rows("GET", "users?select=*&id=eq.\(uid)", token: t)
        }
        return SyncProfile.from(row: rows.first ?? [:], userID: s.userID, email: s.email)
    }

    /// The org's scan jobs, newest change first (paginated so orgs with >300 jobs don't miss older jobs).
    func cloudJobs(client: SupabaseClient) async throws -> (rows: [ScanJobRow], complete: Bool) {
        let pageSize = 300
        let maxPages = 5
        var all: [ScanJobRow] = []
        var embedSupported = true
        var complete = true
        for page in 0..<maxPages {
            let offset = page * pageSize
            let base = "scan_jobs?deleted_at=is.null&order=updated_at.desc&limit=\(pageSize)&offset=\(offset)&select=id,title,site_address,job_id,revision,updated_at,created_at"
            let tryEmbed = embedSupported
            let (batch, embedOK): ([ScanJobRow], Bool) = try await withToken(client) { (t: String) async throws -> ([ScanJobRow], Bool) in
                if tryEmbed {
                    do {
                        let r = try await client.rows("GET", base + ",job:jobs(job_number,client_name)", token: t).compactMap(ScanJobRow.from)
                        return (r, true)
                    } catch SyncError.http(let code, _) where code == 400 || code == 300 {
                        let r = try await client.rows("GET", base, token: t).compactMap(ScanJobRow.from)
                        return (r, false)
                    }
                }
                let r = try await client.rows("GET", base, token: t).compactMap(ScanJobRow.from)
                return (r, false)
            }
            embedSupported = embedOK
            all.append(contentsOf: batch)
            if batch.count < pageSize { break }
            if page == maxPages - 1 { complete = false }
        }
        return (all, complete)
    }

    func recentSecureSuiteJobs(client: SupabaseClient) async throws -> [SecureSuiteJob] {
        try await withToken(client) { t in
            let direct: [SecureSuiteJob]
            do {
                direct = try await client.rows("GET", "jobs?select=\(secureSuiteJobColumns)&order=created_at.desc&limit=200", token: t)
                    .compactMap(SecureSuiteJob.from)
            } catch SyncError.http(let code, _) where code == 401 || code == 403 {
                direct = []
            }
            if !direct.isEmpty { return direct }
            // Trade logins (e.g. restoration crew) may have restricted direct reads on public.jobs:
            // fall back to ops-api?action=my_jobs so assigned jobs always appear.
            if let raw = try? await client.edgeGET("ops-api?action=my_jobs", token: t) {
                return SyncPlanSanitizer.parseOpsApiMyJobs(raw)
            }
            return direct
        }
    }

    func searchSecureSuiteJobs(_ query: String, client: SupabaseClient) async throws -> [SecureSuiteJob] {
        let term = JobPickerFilter.serverTerm(query)
        guard term.count >= 2 else { return [] }
        let head = "jobs?select=\(secureSuiteJobColumns)&order=created_at.desc&limit=50&"
        return try await withToken(client) { (t: String) async throws -> [SecureSuiteJob] in
            let direct: [SecureSuiteJob]
            do {
                let filter = JobPickerFilter.orFilter(term: term, columns: ["job_number", "client_name", "site_address", "site_suburb"])
                direct = try await client.rows("GET", head + filter, token: t).compactMap(SecureSuiteJob.from)
            } catch SyncError.http(let code, _) where code == 400 {
                // job_number is a number column (ilike needs text): search the text columns.
                let filter = JobPickerFilter.orFilter(term: term, columns: ["client_name", "site_address", "site_suburb"])
                direct = try await client.rows("GET", head + filter, token: t).compactMap(SecureSuiteJob.from)
            } catch SyncError.http(let code, _) where code == 401 || code == 403 {
                direct = []
            }
            if !direct.isEmpty { return direct }
            // Postgres RLS returns 200 OK [] for trade users without direct public.jobs access:
            // fall back to ops-api?action=my_jobs and filter locally.
            if let raw = try? await client.edgeGET("ops-api?action=my_jobs", token: t) {
                return SyncPlanSanitizer.parseOpsApiMyJobs(raw).filter { JobPickerFilter.matches(query, job: $0) }
            }
            return []
        }
    }

    /// Loads the price-free Scope of Works + client contact for a linked SecureSuite job.
    func fetchJobScope(jobID: String, client: SupabaseClient) async throws -> SecureSuiteJobScope? {
        let cleanID = jobID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UUID(uuidString: cleanID) != nil else { return nil }
        return try await withToken(client) { t in
            let raw = try await client.edgeGET("ops-api?action=trade_job_detail&jobId=\(cleanID)", token: t)
            return SyncPlanSanitizer.parseOpsApiJobScope(raw)
        }
    }

    // MARK: Client forms (ops-api job_waivers, docs/SYNC.md)

    /// One ops-api call for the client forms screen: GET when `body` is nil, else POST.
    func clientFormsCall(_ pathQuery: String, body: [String: Any]?, client: SupabaseClient) async throws -> Any? {
        try await withToken(client) { t in
            if let body { return try await client.edgePOST(pathQuery, token: t, body: body) }
            return try await client.edgeGET(pathQuery, token: t)
        }
    }

    private func secureSuiteJob(id: String, client: SupabaseClient) async -> SecureSuiteJob? {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard UUID(uuidString: cleanID) != nil else { return nil }
        let rows = try? await withToken(client) { t in
            try await client.rows("GET", "jobs?select=\(secureSuiteJobColumns)&id=eq.\(cleanID)", token: t)
        }
        if let direct = rows?.first.flatMap(SecureSuiteJob.from) { return direct }
        // Trade fallback: resolve via ops-api if RLS hid public.jobs.
        if let scope = try? await fetchJobScope(jobID: cleanID, client: client) {
            return SecureSuiteJob(id: scope.jobID, jobNumber: scope.jobNumber, status: "", type: "",
                                  clientName: scope.clientName, siteAddress: scope.siteAddress, siteSuburb: "", createdAt: nil)
        }
        return nil
    }

    // MARK: Is there anything to do?

    /// Cheap: file sizes and dates (hashes are cached) and the revision from
    /// the org list. No network.
    func needsSync(_ id: UUID, remoteRevision: Int?, remoteKnown: Bool) -> Bool {
        let folder = JobFiles.folder(for: id)
        guard FileManager.default.fileExists(atPath: folder.url.path) else { return false }
        if JobFiles.readMeta(folder)?.demo == true { return false }
        var state = SyncStateStore.load(id)
        if state.archived == true || state.removed == true { return false }
        if Self.scanInProgress(folder) { return false }
        if state.lastRevision == nil { return true }
        if remoteKnown && remoteRevision != state.lastRevision { return true }
        let local = scan(folder, &state)
        let planSHA = hashOf("plan.json", folder.planURL, &state)
        SyncStateStore.save(state, id)
        if planSHA != state.planSHA { return true }
        if local.mapValues(\.sha256) != state.synced { return true }
        if SyncLinks.load(id)?.jobID != state.pushedJobID { return true }
        let meta = JobFiles.readMeta(folder)
        if Self.title(meta) != state.pushedTitle || (meta?.address ?? "") != state.pushedAddress { return true }
        return false
    }

    /// A scan screen is open on this job (or was, within the last 3 hours): leave it alone.
    static func scanInProgress(_ folder: JobFolder) -> Bool {
        let url = ScanOpenMarker.url(folder)
        guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return false }
        return Date().timeIntervalSince(date) < 3 * 3600
    }

    static func title(_ m: JobMeta?) -> String {
        guard let m else { return "Untitled job" }
        var t = m.displayAddress
        if !m.jobRef.isEmpty { t += " · " + m.jobRef }
        return t
    }

    // MARK: Sync one job

    func sync(_ id: UUID, client: SupabaseClient, isJobOpen: @escaping @Sendable () async -> Bool,
              progress: @escaping @Sendable (String) -> Void) async throws -> SyncOutcome {
        guard !inFlight.contains(id) else { return SyncOutcome(status: .syncing(nil)) }
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        let folder = JobFiles.folder(for: id)
        guard FileManager.default.fileExists(atPath: folder.url.path) else { return SyncOutcome(status: .synced(nil)) }
        var changed = false
        for _ in 0..<4 {
            try Task.checkCancellation()
            let pass = try await syncOnce(id, folder: folder, client: client, isJobOpen: isJobOpen, progress: progress)
            if pass.changedLocally { changed = true }
            if let status = pass.status { return SyncOutcome(status: status, changedLocally: changed) }
        }
        throw SyncError.busy
    }

    private struct Pass {
        /// nil = go round again.
        var status: SyncStatus?
        var changedLocally = false
    }

    private func syncOnce(_ id: UUID, folder: JobFolder, client: SupabaseClient,
                          isJobOpen: @escaping @Sendable () async -> Bool,
                          progress: @escaping @Sendable (String) -> Void) async throws -> Pass {
        var state = SyncStateStore.load(id)
        let idText = id.uuidString.lowercased()
        let meta = JobFiles.readMeta(folder)
        let title = Self.title(meta)
        let address = meta?.address ?? ""

        progress("Checking SecureSuite")
        let rows = try await withToken(client) { t in
            try await client.rows("GET", "scan_jobs?id=eq.\(idText)&select=id,org_id,revision,files,job_id,title,site_address,deleted_at",
                                  token: t)
        }

        // 1. No row yet: create it.
        guard let row = rows.first.flatMap(ScanJobRow.from) else {
            if state.lastRevision != nil {
                // It was there and is gone: an admin removed it. Keep this copy, stop sending.
                state.removed = true
                SyncStateStore.save(state, id)
                return Pass(status: .removed)
            }
            let planData = await readPlanData(folder.planURL)
            let link = SyncLinks.load(id)
            let cleanPlan = SyncJSON.object(planData).map { preparePlanForCloud($0, folder: folder) } ?? [String: Any]()
            var body: [String: Any] = ["id": idText, "title": title, "site_address": address,
                                       "plan": cleanPlan, "files": [Any]()]
            body["job_id"] = link.map { $0.jobID as Any } ?? NSNull()
            progress("Adding the job to SecureSuite")
            do {
                let created = try await withToken(client) { t in
                    try await client.rows("POST", "scan_jobs?select=id,org_id,revision", token: t, body: body,
                                          prefer: "return=representation")
                }
                guard let c = created.first.flatMap(ScanJobRow.from) else { throw SyncError.badResponse }
                state.lastRevision = c.revision
                state.orgID = c.orgID
                state.planSHA = planData.map(SyncHash.sha256)
                state.pushedJobID = link?.jobID
                state.pushedTitle = title
                state.pushedAddress = address
                SyncStateStore.save(state, id)
            } catch SyncError.http(let code, let msg) where code == 409 {
                let low = msg.lowercased()
                // Only ignore duplicate primary key (made by an earlier try whose answer was lost);
                // surface FK / constraint errors instead of looping into .busy.
                if low.contains("foreign key") || low.contains("23503") {
                    throw SyncError.http(code, msg)
                }
            }
            return Pass(status: nil)
        }

        if row.deleted {
            state.archived = true
            SyncStateStore.save(state, id)
            return Pass(status: .archived)
        }
        let org = row.orgID
        guard UUID(uuidString: org) != nil else { throw SyncError.badResponse }
        if let old = state.orgID, old != org { state.uploaded = [:] }
        state.orgID = org
        let remoteMoved = state.lastRevision != row.revision
        if remoteMoved, await isJobOpen() {
            SyncStateStore.save(state, id)
            return Pass(status: .waitingForClose)
        }

        var changedLocally = false
        let now = Date()
        // Materialize any newly added inline base64 photos (editor/revisit) to disk BEFORE scanning & uploading!
        var materializedPlanForUpload: [String: Any]?
        if let currentPlanData = await readPlanData(folder.planURL),
           let currentPlan = SyncJSON.object(currentPlanData) {
            materializedPlanForUpload = preparePlanForCloud(currentPlan, folder: folder)
        }

        var local = scan(folder, &state)
        var diff = SyncDiff.compute(local: local.mapValues(\.sha256), remote: row.files.mapValues(\.sha256), base: state.synced)
        if (await isJobOpen()) && !diff.conflicts.isEmpty {
            SyncStateStore.save(state, id)
            return Pass(status: .waitingForClose)
        }

        // 2. What the other phones did.
        if !(await isJobOpen()) && (remoteMoved || !diff.download.isEmpty || !diff.conflicts.isEmpty) {
            let todo = diff.download + diff.conflicts
            let fresh = Set(diff.download)
            for (i, path) in todo.enumerated() {
                try Task.checkCancellation()
                progress("Downloading \(i + 1) of \(todo.count)")
                guard let object = SyncPaths.objectPath(org: org, job: idText, relative: path) else { continue }
                let tmp: URL
                do {
                    tmp = try await withToken(client) { t in try await client.download(objectPath: object, token: t) }
                } catch SyncError.http(let code, _) where code == 404 {
                    continue   // listed but not stored: left in the list, tried again later
                }
                defer { try? FileManager.default.removeItem(at: tmp) }
                let dest = folder.url.appendingPathComponent(path)
                if fresh.contains(path) {
                    try Self.place(tmp, at: dest)
                    changedLocally = true
                    continue
                }
                switch ConflictRule.rule(for: path) {
                case .mergeJSON:
                    if let l = try? Data(contentsOf: dest), let s = try? Data(contentsOf: tmp),
                       let merged = FileMerge.merge(path: path, local: l, server: s) {
                        try merged.write(to: dest, options: .atomic)
                    } else {
                        try Self.place(tmp, at: folder.url.appendingPathComponent(SyncPaths.conflictCopyPath(path, date: now)))
                    }
                    changedLocally = true
                case .keepLocal:
                    break
                case .keepBoth:
                    try Self.place(tmp, at: folder.url.appendingPathComponent(SyncPaths.conflictCopyPath(path, date: now)))
                    changedLocally = true
                }
            }

            if remoteMoved {
                progress("Merging the plan")
                // Re-check right before touching plan.json in case the user opened the job mid-download.
                if await isJobOpen() {
                    SyncStateStore.save(state, id)
                    return Pass(status: .waitingForClose, changedLocally: changedLocally)
                }
                let planRows = try await withToken(client) { t in
                    try await client.rows("GET", "scan_jobs?id=eq.\(idText)&select=plan,revision", token: t)
                }
                if let fetchedRev = SyncJSON.int(planRows.first?["revision"]), fetchedRev != row.revision {
                    // Row moved while we were downloading files; re-run cleanly at the new revision.
                    SyncStateStore.save(state, id)
                    return Pass(status: nil, changedLocally: changedLocally)
                }
                let serverPlan = (planRows.first?["plan"] as? [String: Any]).map { raw in
                    SyncPlanSanitizer.rehydrateInlinePhotos(raw) { rel in JobProcessor.photoDataURL(folder, rel) }
                }
                if ScanJobRow.isRealPlan(serverPlan), let serverPlan {
                    let localData = await readPlanData(folder.planURL)
                    let localPlan = SyncJSON.object(localData)
                    let localSHA = hashOf("plan.json", folder.planURL, &state)
                    let localChanged = state.planSHA == nil || localSHA != state.planSHA
                    if !ScanJobRow.isRealPlan(localPlan) || !localChanged {
                        // Nothing new here: theirs.
                        try await writePlanData(PlanDocument.data(serverPlan), to: folder.planURL)
                        state.planSHA = hashOf("plan.json", folder.planURL, &state)
                        changedLocally = true
                    } else if let localPlan, let localData, !SyncJSON.same(localPlan, serverPlan) {
                        // Both changed: every item kept, this phone's plan saved beside it.
                        let merged = PlanMerge.merge(local: localPlan, server: serverPlan)
                        try localData.write(to: folder.url.appendingPathComponent(SyncPaths.planConflictName(now)), options: .atomic)
                        try await writePlanData(PlanDocument.data(merged.plan), to: folder.planURL)
                        state.note = "Merged with changes from another phone · your version kept as a copy"
                        changedLocally = true
                    }
                    if let updatedData = await readPlanData(folder.planURL),
                       let updatedObj = SyncJSON.object(updatedData) {
                        materializedPlanForUpload = preparePlanForCloud(updatedObj, folder: folder)
                    }
                }
            }
            local = scan(folder, &state)
            diff = SyncDiff.compute(local: local.mapValues(\.sha256), remote: row.files.mapValues(\.sha256), base: state.synced)
        }

        // 3. What this phone did.
        var uploads: [SyncFileEntry] = []
        for path in diff.upload + diff.conflicts {
            guard let e = local[path], row.files[path]?.sha256 != e.sha256, state.uploaded[path] != e.sha256 else { continue }
            uploads.append(e)
        }
        uploads = SyncDiff.uploadOrder(uploads)
        var oversizedSkipped: [String] = []
        for (i, e) in uploads.enumerated() {
            try Task.checkCancellation()
            progress("Uploading \(i + 1) of \(uploads.count)")
            guard let object = SyncPaths.objectPath(org: org, job: idText, relative: e.path) else { continue }
            let file = folder.url.appendingPathComponent(e.path)
            let type = SyncPaths.contentType(for: e.path)
            do {
                try await withToken(client) { t in
                    try await client.upload(file: file, objectPath: object, contentType: type, token: t)
                }
                state.uploaded[e.path] = e.sha256
                SyncStateStore.save(state, id)
            } catch SyncError.http(let code, let msg) where code == 413 || msg.lowercased().contains("too large") || msg.lowercased().contains("maximum allowed size") {
                // Never let a single oversized 3D model or full-res photo permanently block plan.json & readings from syncing!
                oversizedSkipped.append(e.path)
            }
        }

        // 4. The row.
        let skippedSet = Set(oversizedSkipped)
        let localForManifest = local.filter { !skippedSet.contains($0.key) }
        let manifest = SyncDiff.manifest(local: localForManifest, remote: row.files,
                                         removedHere: diff.removedHere, removedRemotely: diff.removedRemotely)
        var listed: [String: String] = [:]
        for e in manifest { listed[e.path] = e.sha256 }
        let manifestChanged = listed != row.files.mapValues(\.sha256)
        let planData = await readPlanData(folder.planURL)
        let planSHA = hashOf("plan.json", folder.planURL, &state)
        let planChanged = planSHA != state.planSHA
        let linkID = SyncLinks.load(id)?.jobID
        // Only push link/title/address if changed locally since last sync (don't clobber web edits with stale local metadata).
        let linkChangedLocally = linkID != state.pushedJobID && linkID != row.jobID
        let titleChangedLocally = (title != state.pushedTitle || address != state.pushedAddress)
            && (title != row.title || address != row.siteAddress)
        if manifestChanged || planChanged || linkChangedLocally || titleChangedLocally {
            var body: [String: Any] = ["files": manifest.map(\.json)]
            if planChanged {
                let clean = materializedPlanForUpload
                    ?? SyncJSON.object(planData).map { preparePlanForCloud($0, folder: folder) }
                    ?? [String: Any]()
                body["plan"] = clean
            }
            if linkChangedLocally { body["job_id"] = linkID.map { $0 as Any } ?? NSNull() }
            if titleChangedLocally {
                body["title"] = title
                body["site_address"] = address
            }
            progress("Saving to SecureSuite")
            let updated = try await withToken(client) { t in
                try await client.rows("PATCH", "scan_jobs?id=eq.\(idText)&revision=eq.\(row.revision)&select=id,org_id,revision",
                                      token: t, body: body, prefer: "return=representation")
            }
            guard let u = updated.first.flatMap(ScanJobRow.from) else {
                // Another phone saved in between: round again (its changes come first).
                SyncStateStore.save(state, id)
                return Pass(status: nil, changedLocally: changedLocally)
            }
            state.lastRevision = u.revision
        } else {
            state.lastRevision = row.revision
        }
        state.planSHA = planSHA
        state.synced = localForManifest.mapValues(\.sha256)
        state.uploaded = [:]
        state.pushedJobID = linkID
        state.pushedTitle = title
        state.pushedAddress = address
        state.missing = manifest.filter { local[$0.path] == nil }.map(\.path)
        if !oversizedSkipped.isEmpty {
            state.note = "Plan & readings synced · skipped oversized file (\(oversizedSkipped.joined(separator: ", ")))"
        }
        state.lastSyncedAt = Date()
        SyncStateStore.save(state, id)
        return Pass(status: .synced(state.lastSyncedAt), changedLocally: changedLocally)
    }

    // MARK: Download a job that is only on SecureSuite

    func download(_ id: UUID, client: SupabaseClient, progress: @escaping @Sendable (String) -> Void) async throws {
        let final = JobFiles.folder(for: id)
        let fm = FileManager.default
        if fm.fileExists(atPath: final.url.path) { return }
        guard !inFlight.contains(id) else { throw SyncError.local("Already downloading") }
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        let idText = id.uuidString.lowercased()
        progress("Opening")
        let rows = try await withToken(client) { t in
            try await client.rows("GET", "scan_jobs?id=eq.\(idText)&select=*", token: t)
        }
        guard let row = rows.first.flatMap(ScanJobRow.from), !row.deleted else {
            throw SyncError.local("This job is no longer on SecureSuite")
        }
        // Built beside the jobs (a name the jobs list ignores), moved in when complete.
        let incoming = JobFiles.root.appendingPathComponent(".incoming-\(id.uuidString)", isDirectory: true)
        try? fm.removeItem(at: incoming)
        try fm.createDirectory(at: incoming.appendingPathComponent("rooms", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: incoming.appendingPathComponent("photos", isDirectory: true), withIntermediateDirectories: true)
        do {
            let files = SyncDiff.uploadOrder(Array(row.files.values))
            for (i, e) in files.enumerated() {
                try Task.checkCancellation()
                progress("Downloading \(i + 1) of \(files.count)")
                guard let object = SyncPaths.objectPath(org: row.orgID, job: idText, relative: e.path) else { continue }
                do {
                    let tmp = try await withToken(client) { t in try await client.download(objectPath: object, token: t) }
                    defer { try? fm.removeItem(at: tmp) }
                    try Self.place(tmp, at: incoming.appendingPathComponent(e.path))
                } catch SyncError.http(let code, _) where code == 404 {
                    continue
                }
            }
            let staged = JobFolder(url: incoming)
            if row.hasPlan, let plan = row.plan {
                let hydrated = SyncPlanSanitizer.rehydrateInlinePhotos(plan) { rel in JobProcessor.photoDataURL(staged, rel) }
                try PlanDocument.data(hydrated).write(to: staged.planURL, options: .atomic)
            }
            if JobFiles.readMeta(staged) == nil {
                let plan = row.plan
                let rooms = (plan?["rooms"] as? [Any])?.count ?? 0
                let readings = ((plan?["markup"] as? [String: Any])?["readings"] as? [[String: Any]])?
                    .filter { (($0["kind"] as? String) ?? "reading") == "reading" }.count ?? 0
                let meta = JobMeta(id: id, address: row.siteAddress.isEmpty ? row.title : row.siteAddress,
                                   jobRef: (plan?["jobRef"] as? String) ?? "", createdAt: row.createdAt ?? Date(),
                                   roomCount: rooms, totalArea: 0, readingCount: readings, note: nil, demo: nil)
                try JobFiles.writeMeta(meta, staged)
            }
            let linkURL = incoming.appendingPathComponent(SyncPaths.linkFile)
            if let jid = row.jobID, !fm.fileExists(atPath: linkURL.path) {
                let job = await secureSuiteJob(id: jid, client: client)
                let link = job.map { SecureSuiteLink(job: $0) }
                    ?? SecureSuiteLink(jobID: jid, jobNumber: "", clientName: "", siteAddress: row.siteAddress)
                let e = JSONEncoder()
                e.outputFormatting = [.prettyPrinted, .sortedKeys]
                try e.encode(link).write(to: linkURL, options: .atomic)
            }
            try Task.checkCancellation()
            if fm.fileExists(atPath: final.url.path) { try? fm.removeItem(at: incoming); return }
            try fm.moveItem(at: incoming, to: final.url)
        } catch {
            try? fm.removeItem(at: incoming)
            throw error
        }

        // In step with the row from the start.
        var state = JobSyncState()
        state.lastRevision = row.revision
        state.orgID = row.orgID
        let local = scan(final, &state)
        state.planSHA = hashOf("plan.json", final.planURL, &state)
        state.synced = local.mapValues(\.sha256)
        state.pushedJobID = row.jobID
        state.pushedTitle = row.title
        state.pushedAddress = row.siteAddress
        state.missing = row.files.keys.filter { local[$0] == nil }.sorted()
        state.lastSyncedAt = Date()
        SyncStateStore.save(state, id)
    }

    // MARK: Files

    /// Every syncable file of the job folder with its sha256 (cached by size and date).
    private func scan(_ folder: JobFolder, _ state: inout JobSyncState) -> [String: SyncFileEntry] {
        let root = folder.url.resolvingSymlinksInPath()
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var out: [String: SyncFileEntry] = [:]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles]) else { return out }
        var seen: Set<String> = ["plan.json"]
        for case let url as URL in walker {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let full = url.resolvingSymlinksInPath().path
            guard full.hasPrefix(prefix) else { continue }
            let rel = String(full.dropFirst(prefix.count))
            guard SyncPaths.isSyncable(rel), let sha = hashOf(rel, url, &state) else { continue }
            seen.insert(rel)
            let mtime = v.contentModificationDate ?? Date()
            out[rel] = SyncFileEntry(path: rel, kind: SyncPaths.kind(for: rel), bytes: v.fileSize ?? 0,
                                     sha256: sha, updatedAt: SyncTime.string(mtime))
        }
        state.hashes = state.hashes.filter { seen.contains($0.key) }
        return out
    }

    private func hashOf(_ rel: String, _ url: URL, _ state: inout JobSyncState) -> String? {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
              v.isRegularFile == true else { return nil }
        let size = v.fileSize ?? 0
        let mtime = v.contentModificationDate?.timeIntervalSince1970 ?? 0
        if let c = state.hashes[rel], c.size == size, c.mtime == mtime { return c.sha }
        guard let sha = try? SyncHash.sha256(fileAt: url) else { return nil }
        state.hashes[rel] = HashCacheEntry(size: size, mtime: mtime, sha: sha)
        return sha
    }

    static func place(_ tmp: URL, at dest: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dest.path) {
            _ = try fm.replaceItemAt(dest, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: dest)
        }
    }
}
