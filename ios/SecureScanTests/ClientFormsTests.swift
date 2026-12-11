//
//  ClientFormsTests.swift
//  SecureScanTests
//
//  Client forms (waivers and the Authority to Proceed), pure logic only:
//  reading ops-api job_waivers, what is still needed, the request bodies.
//

import XCTest

final class ClientFormsTests: XCTestCase {

    private let reply: [String: Any] = [
        "ok": true,
        "job": ["id": "j1", "job_number": "SWRESTO-261800", "client_name": "Pat Example", "client_phone": "0400 111 222",
                "site_address": "7 Example Court", "site_suburb": "Morley"],
        "templates": [
            ["type": "authority_to_proceed", "title": "Authority to Proceed, Remove and Dispose", "short_label": "Authority to Proceed",
             "summary": "s", "requires_custom_notes": false, "requires_technician_signature": true,
             "notes_placeholder": "Optional", "clauses": ["One.", "Two."]],
            ["type": "general_waiver", "title": "General On-Site Job Waiver", "short_label": "General Waiver",
             "summary": "s", "requires_custom_notes": true, "requires_technician_signature": false,
             "notes_placeholder": "Required", "clauses": ["A."]],
        ],
        "signer_roles": [["value": "insured", "label": "Insured property owner"],
                         ["value": "authorised_representative", "label": "Owner's authorised representative"]],
        "waivers": [["id": "w1", "waiver_type": "authority_to_proceed", "signer_name": "Pat Example",
                     "signed_at": "2026-12-11T02:00:00.123Z", "pdf_url": "https://x.supabase.co/a.pdf", "signed_via": "link"]],
        "links": [["id": "l1", "waiver_type": "general_waiver", "status": "pending", "url": "https://example.com/sign?t=abc",
                   "expires_at": "2026-12-18T02:00:00Z"],
                  ["id": "l2", "waiver_type": "general_waiver", "status": "expired", "url": NSNull(), "expires_at": "2026-12-01T00:00:00Z"]],
    ]

    func testParsesTheServerReply() throws {
        let s = try XCTUnwrap(ClientForms.parse(reply))
        XCTAssertEqual(s.jobNumber, "SWRESTO-261800")
        XCTAssertEqual(s.siteAddress, "7 Example Court, Morley")
        XCTAssertEqual(s.templates.map(\.type), ["authority_to_proceed", "general_waiver"])
        XCTAssertTrue(s.templates[0].requiresTechnicianSignature)
        XCTAssertEqual(s.templates[0].clauses.count, 2)
        XCTAssertEqual(s.roles.map(\.value), ["insured", "authorised_representative"])
        XCTAssertEqual(s.signed.first?.title, "Authority to Proceed, Remove and Dispose")
        XCTAssertEqual(s.signed.first?.byLink, true)
        XCTAssertNotNil(s.signed.first?.signedAt)
        XCTAssertEqual(s.pendingLinks.map(\.id), ["l1"])
        XCTAssertNil(s.links[1].url)
    }

    func testRefusesAReplyWithoutTemplates() {
        XCTAssertNil(ClientForms.parse(["ok": false, "error": "Job not found"]))
        XCTAssertNil(ClientForms.parse(nil))
    }

    func testNeverOffersATenant() throws {
        var r = reply
        r["signer_roles"] = []
        let s = try XCTUnwrap(ClientForms.parse(r))
        XCTAssertFalse(s.roles.contains { $0.value == "tenant" || $0.value == "site_contact" })
        XCTAssertEqual(s.roles.first?.value, "insured")
    }

    func testTheAuthorityNeedsBothSignatures() throws {
        let t = try XCTUnwrap(ClientForms.parse(reply)?.templates.first)
        var i = ClientForms.SignHereInput()
        XCTAssertEqual(ClientForms.missingToSign(t, i),
                       ["your name", "your signature", "the client's full name", "the client's tick", "the client's signature"])
        i.technicianName = "Jean"; i.technicianSigned = true
        i.signerName = "Pat Example"; i.acknowledged = true; i.clientSigned = true
        XCTAssertEqual(ClientForms.missingToSign(t, i), [])
        XCTAssertEqual(ClientForms.missingToSendLink(t, technicianName: "Jean", technicianSigned: false, notes: ""), ["your signature"])
    }

    func testTheGeneralWaiverNeedsNotes() throws {
        let t = try XCTUnwrap(ClientForms.parse(reply)?.templates.last)
        var i = ClientForms.SignHereInput(signerName: "Pat Example", acknowledged: true, clientSigned: true)
        XCTAssertEqual(ClientForms.missingToSign(t, i), ["site notes (at least 10 letters)"])
        i.notes = "Client asked us to leave the cabinets."
        XCTAssertEqual(ClientForms.missingToSign(t, i), [])
        XCTAssertEqual(ClientForms.stillNeeded(["a", "b"]), "Still needed: a, b.")
        XCTAssertEqual(ClientForms.stillNeeded([]), "")
    }

    func testBodiesMatchTheServerContract() throws {
        let t = try XCTUnwrap(ClientForms.parse(reply)?.templates.first)
        let id = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
        let i = ClientForms.SignHereInput(signerName: "  Pat   Example ", signerRole: "insured", acknowledged: true,
                                          notes: " ", clientSigned: true, technicianName: "Jean", technicianSigned: true)
        let b = ClientForms.submitBody(jobID: "j1", requestID: id, template: t, input: i,
                                       clientPNG: Data([1, 2]), technicianPNG: Data([3]))
        XCTAssertEqual(b["request_id"] as? String, "11111111-2222-4333-8444-555555555555")
        XCTAssertEqual(b["waiver_type"] as? String, "authority_to_proceed")
        XCTAssertEqual(b["signer_name"] as? String, "Pat Example")
        XCTAssertEqual(b["acknowledged"] as? Bool, true)
        XCTAssertEqual(b["signature_png"] as? String, "data:image/png;base64,AQI=")
        XCTAssertEqual(b["technician_signature_png"] as? String, "data:image/png;base64,Aw==")
        XCTAssertNil(b["custom_notes"])
        let l = ClientForms.linkBody(jobID: "j1", requestID: id, template: t, notes: "Kitchen", technicianName: "Jean", technicianPNG: nil)
        XCTAssertEqual(l["custom_notes"] as? String, "Kitchen")
        XCTAssertNil(l["technician_signature_png"])
        XCTAssertNil(l["signer_name"])
    }

    func testLinkReplyAndTextMessage() throws {
        let made = try XCTUnwrap(ClientForms.parseLinkMade([
            "link": ["url": "https://example.com/sign?t=abc", "expires_at": "2026-12-18T02:00:00Z"],
            "message_text": "Hi Pat, please sign here: https://example.com/sign?t=abc",
            "client_phone": "0400 111 222",
        ]))
        XCTAssertEqual(made.clientPhone, "0400 111 222")
        let sms = try XCTUnwrap(ClientForms.smsURL(phone: made.clientPhone, message: made.message))
        XCTAssertTrue(sms.absoluteString.hasPrefix("sms:0400111222&body=Hi%20Pat"))
        XCTAssertFalse(sms.absoluteString.contains("?t=abc"), "the link's ? and = must be escaped inside the body")
        XCTAssertNil(ClientForms.parseLinkMade(["link": ["url": "http://insecure.example"]]))
    }

    func testRefusalsInPlainWords() {
        XCTAssertEqual(ClientForms.words(SyncError.http(400, "Only the insured property owner can sign.")),
                       "Only the insured property owner can sign.")
        XCTAssertTrue(ClientForms.words(SyncError.offline).contains("Nothing was saved"))
        XCTAssertTrue(ClientForms.words(SyncError.http(502, "")).contains("Nothing was saved"))
    }
}
