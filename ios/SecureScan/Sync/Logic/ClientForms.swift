//
//  ClientForms.swift
//  SecureScan
//
//  Client waivers and the Authority to Proceed, pure logic only (no UI, no
//  network): reads ops-api `job_waivers`, says what is still needed before a
//  form can be saved, and builds the bodies for `submit_job_waiver` and
//  `create_waiver_link`. The server owns every form's wording, files the
//  signed PDF on the job, and refuses a tenant; the app never words a form.
//  Contract: secureworks-backend docs/job-waivers-v1.md.
//

import Foundation

struct ClientFormTemplate: Equatable, Identifiable {
    var type: String
    var title: String
    var shortLabel: String
    var summary: String
    var requiresNotes: Bool
    var requiresTechnicianSignature: Bool
    var notesPlaceholder: String
    var clauses: [String]
    var id: String { type }
}

struct ClientFormRole: Equatable, Identifiable {
    var value: String
    var label: String
    var id: String { value }
}

/// A form already signed on this job.
struct ClientFormSigned: Equatable, Identifiable {
    var id: String
    var type: String
    var title: String
    var signerName: String
    var signedAt: Date?
    var pdfURL: URL?
    var byLink: Bool
}

/// A link sent to the client. Cancelled links are never listed by the server.
struct ClientFormLink: Equatable, Identifiable {
    var id: String
    var type: String
    /// pending, signed or expired.
    var status: String
    var url: URL?
    var expiresAt: Date?
}

struct ClientFormsState: Equatable {
    var jobNumber: String
    var clientName: String
    var clientPhone: String
    var siteAddress: String
    var templates: [ClientFormTemplate]
    var roles: [ClientFormRole]
    var signed: [ClientFormSigned]
    var links: [ClientFormLink]

    var pendingLinks: [ClientFormLink] { links.filter { $0.status == "pending" } }

    func template(_ type: String) -> ClientFormTemplate? { templates.first { $0.type == type } }
    func title(_ type: String) -> String { template(type)?.title ?? type.replacingOccurrences(of: "_", with: " ").capitalized }
}

/// What came back from making a link.
struct ClientFormLinkMade: Equatable {
    var url: URL
    var message: String
    var clientPhone: String
    var expiresAt: Date?
}

enum ClientForms {

    // MARK: Reading the server

    static func parse(_ any: Any?) -> ClientFormsState? {
        guard let d = any as? [String: Any], let rawTemplates = d["templates"] as? [[String: Any]] else { return nil }
        let job = d["job"] as? [String: Any] ?? [:]
        let templates: [ClientFormTemplate] = rawTemplates.compactMap { t in
            guard let type = str(t["type"]), !type.isEmpty, let title = str(t["title"]) else { return nil }
            return ClientFormTemplate(
                type: type,
                title: title,
                shortLabel: str(t["short_label"]) ?? title,
                summary: str(t["summary"]) ?? "",
                requiresNotes: (t["requires_custom_notes"] as? Bool) ?? false,
                requiresTechnicianSignature: (t["requires_technician_signature"] as? Bool) ?? false,
                notesPlaceholder: str(t["notes_placeholder"]) ?? "",
                clauses: (t["clauses"] as? [Any])?.compactMap { $0 as? String } ?? [])
        }
        var roles: [ClientFormRole] = ((d["signer_roles"] as? [[String: Any]]) ?? []).compactMap { r in
            guard let v = str(r["value"]), !v.isEmpty else { return nil }
            return ClientFormRole(value: v, label: str(r["label"]) ?? v)
        }
        if roles.isEmpty { roles = defaultRoles }
        let titles = Dictionary(templates.map { ($0.type, $0.title) }, uniquingKeysWith: { a, _ in a })
        let signed: [ClientFormSigned] = ((d["waivers"] as? [[String: Any]]) ?? []).compactMap { w in
            guard let id = str(w["id"]) else { return nil }
            let type = str(w["waiver_type"]) ?? ""
            return ClientFormSigned(
                id: id,
                type: type,
                title: str(w["title"]) ?? titles[type] ?? type,
                signerName: str(w["signer_name"]) ?? "",
                signedAt: date(w["signed_at"]),
                pdfURL: str(w["pdf_url"]).flatMap(httpsURL),
                byLink: str(w["signed_via"]) == "link")
        }
        let links: [ClientFormLink] = ((d["links"] as? [[String: Any]]) ?? []).compactMap { l in
            guard let id = str(l["id"]) else { return nil }
            return ClientFormLink(id: id, type: str(l["waiver_type"]) ?? "", status: str(l["status"]) ?? "",
                                  url: str(l["url"]).flatMap(httpsURL), expiresAt: date(l["expires_at"]))
        }
        let address = [str(job["site_address"]), str(job["site_suburb"])]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return ClientFormsState(
            jobNumber: SyncJSON.string(job["job_number"]) ?? "",
            clientName: str(job["client_name"]) ?? "",
            clientPhone: str(job["client_phone"]) ?? "",
            siteAddress: address.reduce(into: [String]()) { out, s in
                if !out.contains(where: { $0.localizedCaseInsensitiveContains(s) }) { out.append(s) }
            }.joined(separator: ", "),
            templates: templates, roles: roles, signed: signed, links: links)
    }

    static func parseLinkMade(_ any: Any?) -> ClientFormLinkMade? {
        guard let d = any as? [String: Any], let link = d["link"] as? [String: Any],
              let url = str(link["url"]).flatMap(httpsURL) else { return nil }
        return ClientFormLinkMade(url: url,
                                  message: str(d["message_text"]) ?? url.absoluteString,
                                  clientPhone: str(d["client_phone"]) ?? "",
                                  expiresAt: date(link["expires_at"]))
    }

    /// Only the insured owner or their representative may sign.
    static let defaultRoles = [
        ClientFormRole(value: "insured", label: "Insured property owner"),
        ClientFormRole(value: "authorised_representative", label: "Owner's authorised representative"),
    ]

    // MARK: What is still needed

    struct SignHereInput: Equatable {
        var signerName = ""
        var signerRole = "insured"
        var acknowledged = false
        var notes = ""
        var clientSigned = false
        var technicianName = ""
        var technicianSigned = false
    }

    /// Plain words for what is missing before Save; empty when it can be saved.
    static func missingToSign(_ t: ClientFormTemplate, _ input: SignHereInput) -> [String] {
        var out: [String] = []
        if t.requiresTechnicianSignature {
            if clean(input.technicianName).count < 2 { out.append("your name") }
            if !input.technicianSigned { out.append("your signature") }
        }
        if clean(input.signerName).count < 2 { out.append("the client's full name") }
        if !input.acknowledged { out.append("the client's tick") }
        if !input.clientSigned { out.append("the client's signature") }
        if t.requiresNotes && clean(input.notes).count < 10 { out.append("site notes (at least 10 letters)") }
        return out
    }

    /// What is missing before a link can be made (the client does the rest).
    static func missingToSendLink(_ t: ClientFormTemplate, technicianName: String, technicianSigned: Bool, notes: String) -> [String] {
        var out: [String] = []
        if t.requiresTechnicianSignature {
            if clean(technicianName).count < 2 { out.append("your name") }
            if !technicianSigned { out.append("your signature") }
        }
        if t.requiresNotes && clean(notes).count < 10 { out.append("site notes (at least 10 letters)") }
        return out
    }

    static func stillNeeded(_ missing: [String]) -> String {
        guard !missing.isEmpty else { return "" }
        return "Still needed: " + missing.joined(separator: ", ") + "."
    }

    // MARK: Request bodies

    static func submitBody(jobID: String, requestID: UUID, template t: ClientFormTemplate, input: SignHereInput,
                           clientPNG: Data, technicianPNG: Data?) -> [String: Any] {
        var b: [String: Any] = [
            "job_id": jobID,
            "request_id": requestID.uuidString.lowercased(),
            "waiver_type": t.type,
            "signer_name": clean(input.signerName),
            "signer_role": input.signerRole,
            "acknowledged": input.acknowledged,
            "signature_png": dataURL(clientPNG),
        ]
        let notes = input.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { b["custom_notes"] = notes }
        if let technicianPNG {
            b["technician_name"] = clean(input.technicianName)
            b["technician_signature_png"] = dataURL(technicianPNG)
        }
        return b
    }

    static func linkBody(jobID: String, requestID: UUID, template t: ClientFormTemplate, notes: String,
                         technicianName: String, technicianPNG: Data?) -> [String: Any] {
        var b: [String: Any] = [
            "job_id": jobID,
            "request_id": requestID.uuidString.lowercased(),
            "waiver_type": t.type,
        ]
        let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { b["custom_notes"] = n }
        if let technicianPNG {
            b["technician_name"] = clean(technicianName)
            b["technician_signature_png"] = dataURL(technicianPNG)
        }
        return b
    }

    static func dataURL(_ png: Data) -> String { "data:image/png;base64," + png.base64EncodedString() }

    // MARK: Sending the link from the phone

    /// The Messages app with the text filled in. The app sends nothing itself.
    static func smsURL(phone: String, message: String) -> URL? {
        let digits = phone.filter { $0.isNumber || $0 == "+" }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        guard let body = message.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "sms:\(digits)&body=\(body)")
    }

    // MARK: Words

    /// A refusal in plain words. ops-api's own message is used when it sent one.
    static func words(_ error: Error) -> String {
        switch SyncError.wrap(error) {
        case .offline: return "No internet connection. Nothing was saved. Try again when you're online."
        case .notSignedIn: return "You're signed out of SecureSuite. Sign in and try again."
        case .notConfigured: return "SecureSuite isn't set up in this build."
        case .http(let status, let message):
            let m = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if status == 403 { return m.isEmpty ? "You're not on this job, so you can't get forms signed on it." : m }
            if status >= 500 { return "SecureSuite isn't answering. Nothing was saved. Try again soon." }
            if !m.isEmpty { return m }
            return "That didn't work. Try again."
        default: return "That didn't work. Try again."
        }
    }

    static func when(_ d: Date?) -> String {
        guard let d else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_AU")
        f.timeZone = TimeZone(identifier: "Australia/Perth")
        f.dateFormat = "d MMM yyyy, h:mm a"
        return f.string(from: d)
    }

    // MARK: Helpers

    static func clean(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func str(_ any: Any?) -> String? {
        guard let s = any as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private static func httpsURL(_ s: String) -> URL? {
        guard let u = URL(string: s), u.scheme?.lowercased() == "https" else { return nil }
        return u
    }

    static func date(_ any: Any?) -> Date? {
        guard let s = any as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
