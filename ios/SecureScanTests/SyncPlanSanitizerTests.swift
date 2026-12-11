//
//  SyncPlanSanitizerTests.swift
//  SecureScanTests
//

import XCTest

final class SyncPlanSanitizerTests: XCTestCase {

    func testStripsBase64PhotosAndRehydrates() {
        let plan: [String: Any] = [
            "version": 1,
            "markup": [
                "readings": [
                    ["id": "m1", "value": 42.0, "photo": "data:image/jpeg;base64,/9j/4AAQSkZJRg=="],
                    ["id": "m2", "value": 18.0, "photoFile": "photos/custom.jpg", "photo": "data:image/jpeg;base64,AAAA"],
                ],
                "sources": [
                    ["id": "s1", "label": "Burst pipe", "photo": "data:image/jpeg;base64,BBBB"],
                ],
                "removals": [
                    ["id": "x1", "photos": [["stage": "before", "photo": "data:image/jpeg;base64,CCCC"]]],
                ],
            ],
        ]

        let stripped = SyncPlanSanitizer.stripInlinePhotos(plan)
        let markup = stripped["markup"] as? [String: Any]
        let readings = markup?["readings"] as? [[String: Any]]
        let sources = markup?["sources"] as? [[String: Any]]
        let removals = markup?["removals"] as? [[String: Any]]
        XCTAssertEqual(readings?[0]["photo"] as? String, "photos/m1.jpg")
        XCTAssertEqual(readings?[1]["photo"] as? String, "photos/custom.jpg")
        XCTAssertEqual(sources?[0]["photo"] as? String, "photos/s1.jpg")
        let remPhotos = removals?[0]["photos"] as? [[String: Any]]
        XCTAssertEqual(remPhotos?[0]["photo"] as? String, "photos/x1-1.jpg")

        let rehydrated = SyncPlanSanitizer.rehydrateInlinePhotos(stripped) { rel in
            "data:image/jpeg;base64,HYDRATED(\(rel))"
        }
        let rMarkup = rehydrated["markup"] as? [String: Any]
        let rReadings = rMarkup?["readings"] as? [[String: Any]]
        XCTAssertEqual(rReadings?[0]["photo"] as? String, "data:image/jpeg;base64,HYDRATED(photos/m1.jpg)")
    }

    func testParsesOpsApiMyJobsAndJobScopeStrippingPrices() {
        let myJobsPayload: [String: Any] = [
            "assignments": [
                [
                    "job": [
                        "id": "11111111-1111-1111-1111-111111111111",
                        "job_number": "SWRESTO-261801",
                        "status": "scheduled",
                        "type": "makesafe",
                        "client_name": "Jane Doe",
                        "site_address": "10 Sample St",
                        "site_suburb": "Gwelup",
                    ],
                ],
            ],
        ]
        let jobs = SyncPlanSanitizer.parseOpsApiMyJobs(myJobsPayload)
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(jobs[0].jobNumber, "SWRESTO-261801")
        XCTAssertEqual(jobs[0].addressLine, "10 Sample St, Gwelup")

        let detailPayload: [String: Any] = [
            "job": [
                "id": "11111111-1111-1111-1111-111111111111",
                "job_number": "SWRESTO-261801",
                "client_name": "Jane Doe",
                "client_phone": "0400 000 000",
                "site_address": "10 Sample St",
                "site_suburb": "Gwelup",
                "metadata": ["builder_reference": "MLR-50012"],
            ],
            "work_order_brief": [
                "summary": "Attend Gwelup water leak inspection. Allowance $250.00 ex GST.",
                "items": [
                    ["title": "Inspect laundry and ensuite", "steps": ["Check moisture behind shower", "Report back"]],
                ],
            ],
        ]
        let scope = SyncPlanSanitizer.parseOpsApiJobScope(detailPayload)
        XCTAssertNotNil(scope)
        XCTAssertEqual(scope?.builderRef, "MLR-50012")
        XCTAssertFalse(scope?.summary.contains("$250") ?? true)
        XCTAssertEqual(scope?.scopeItems.count, 1)
    }

    func testParsesSecureScanDeepLink() {
        let url = URL(string: "securescan://job?job_id=2CBE6651-3ED5-4772-B795-A99CC4A65933&job_number=SWRESTO-269999&address=12%20Sample%20Street%2C%20Testwood&client=Alex%20Sample")!
        let parsed = SyncPlanSanitizer.parseDeepLink(url)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.jobID, "2cbe6651-3ed5-4772-b795-a99cc4a65933")
        XCTAssertEqual(parsed?.jobNumber, "SWRESTO-269999")
        XCTAssertEqual(parsed?.address, "12 Sample Street, Testwood")
        XCTAssertEqual(parsed?.clientName, "Alex Sample")
        XCTAssertNil(SyncPlanSanitizer.parseDeepLink(URL(string: "https://example.com")!))
        // Reject wrong host or invalid UUID / control characters.
        XCTAssertNil(SyncPlanSanitizer.parseDeepLink(URL(string: "securescan://evil?job_id=2CBE6651-3ED5-4772-B795-A99CC4A65933")!))
        XCTAssertNil(SyncPlanSanitizer.parseDeepLink(URL(string: "securescan://job?job_id=not-a-uuid")!))
    }

    func testMaterializeWritesBase64ToDiskAndPreservesVisit1() {
        var written: [String: Data] = ["photos/m1.jpg": Data([0x01, 0x02])]
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let jpgBase64 = "/9j/4AAQSkZJRgABAQAAAQABAAD/"
        let plan: [String: Any] = [
            "version": 1,
            "markup": [
                "readings": [
                    ["id": "m1", "value": 31.0, "photo": "data:image/jpeg;base64,\(jpgBase64)"],
                ],
                "brand": [
                    "name": "SecureWorks WA",
                    "logo": "data:image/png;base64,\(pngBase64)",
                ],
            ],
        ]
        let stripped = SyncPlanSanitizer.materializeAndStripInlinePhotos(
            plan,
            fileExists: { written[$0] != nil },
            writeFile: { path, data in
                written[path] = data
                return true
            }
        )
        let markup = stripped["markup"] as? [String: Any]
        let readings = markup?["readings"] as? [[String: Any]]
        let readingPath = readings?[0]["photo"] as? String
        XCTAssertNotNil(readingPath)
        // Must not overwrite existing Visit 1 file "photos/m1.jpg"
        XCTAssertNotEqual(readingPath, "photos/m1.jpg")
        XCTAssertEqual(written["photos/m1.jpg"], Data([0x01, 0x02]))
        XCTAssertNotNil(readingPath.flatMap { written[$0] })

        // brand.logo must be materialized and rehydratable
        let brand = markup?["brand"] as? [String: Any]
        let logoPath = brand?["logo"] as? String
        XCTAssertNotNil(logoPath)
        XCTAssertFalse(logoPath?.hasPrefix("data:") ?? true)
        XCTAssertNotNil(logoPath.flatMap { written[$0] })

        let rehydrated = SyncPlanSanitizer.rehydrateInlinePhotos(stripped) { rel in
            guard let d = written[rel] else { return nil }
            let mime = rel.hasSuffix(".png") ? "image/png" : "image/jpeg"
            return "data:\(mime);base64,\(d.base64EncodedString())"
        }
        let rBrand = (rehydrated["markup"] as? [String: Any])?["brand"] as? [String: Any]
        XCTAssertTrue((rBrand?["logo"] as? String)?.hasPrefix("data:image/png;base64,") ?? false)
    }

    func testSetupVisitPhotosStripAndRehydrate() {
        let plan: [String: Any] = [
            "markup": [
                "equipment": [
                    ["id": "e1", "status": "planned", "placed": "v2",
                     "photos": [["visit": "v2", "photo": "data:image/jpeg;base64,DDDD"]]],
                    ["id": "e2", "status": "not_needed"],
                ],
                "setup": [
                    "visit": "v2",
                    "arrival": [["id": "a1", "photo": "data:image/jpeg;base64,EEEE"]],
                    "signoff": ["method": "signed", "name": "Demo Owner",
                                "signature": ["photo": "data:image/png;base64,iVBORw0KGgo="]],
                ],
            ],
        ]
        let stripped = SyncPlanSanitizer.stripInlinePhotos(plan)
        let markup = stripped["markup"] as? [String: Any]
        let eq = markup?["equipment"] as? [[String: Any]]
        XCTAssertEqual((eq?[0]["photos"] as? [[String: Any]])?[0]["photo"] as? String, "photos/equip-e1-1.jpg")
        XCTAssertNil(eq?[1]["photos"])
        let setup = markup?["setup"] as? [String: Any]
        XCTAssertEqual((setup?["arrival"] as? [[String: Any]])?[0]["photo"] as? String, "photos/setup-a1.jpg")
        let sig = (setup?["signoff"] as? [String: Any])?["signature"] as? [String: Any]
        XCTAssertEqual(sig?["photo"] as? String, "photos/setup-signature.png")
        XCTAssertEqual((setup?["signoff"] as? [String: Any])?["name"] as? String, "Demo Owner")

        let rehydrated = SyncPlanSanitizer.rehydrateInlinePhotos(stripped) { rel in "data:image/jpeg;base64,H(\(rel))" }
        let rm = rehydrated["markup"] as? [String: Any]
        let rs = rm?["setup"] as? [String: Any]
        XCTAssertEqual((rs?["arrival"] as? [[String: Any]])?[0]["photo"] as? String, "data:image/jpeg;base64,H(photos/setup-a1.jpg)")
        XCTAssertEqual(((rs?["signoff"] as? [String: Any])?["signature"] as? [String: Any])?["photo"] as? String,
                       "data:image/jpeg;base64,H(photos/setup-signature.png)")
        XCTAssertEqual(((rm?["equipment"] as? [[String: Any]])?[0]["photos"] as? [[String: Any]])?[0]["photo"] as? String,
                       "data:image/jpeg;base64,H(photos/equip-e1-1.jpg)")
    }

    func testCompletionVisitPhotosStripAndRehydrate() {
        let plan: [String: Any] = [
            "markup": [
                "equipment": [
                    ["id": "e1", "placed": "v2", "removed": "v3",
                     "photos": [["visit": "v2", "photo": "data:image/jpeg;base64,DDDD"],
                                ["visit": "v3", "stage": "removed", "photo": "data:image/jpeg;base64,FFFF"]]],
                ],
                "completion": [
                    "visit": "v3",
                    "photos": [["id": "cp1", "photo": "data:image/jpeg;base64,GGGG", "from": "library", "caption": "Laundry"]],
                    "signoff": ["method": "signed", "name": "Demo Client",
                                "signature": ["photo": "data:image/png;base64,iVBORw0KGgo="]],
                ],
            ],
        ]
        let stripped = SyncPlanSanitizer.stripInlinePhotos(plan)
        let markup = stripped["markup"] as? [String: Any]
        let eq = markup?["equipment"] as? [[String: Any]]
        XCTAssertEqual((eq?[0]["photos"] as? [[String: Any]])?[1]["photo"] as? String, "photos/equip-e1-2.jpg")
        let completion = markup?["completion"] as? [String: Any]
        let photo = (completion?["photos"] as? [[String: Any]])?[0]
        XCTAssertEqual(photo?["photo"] as? String, "photos/completion-cp1.jpg")
        XCTAssertEqual(photo?["caption"] as? String, "Laundry")
        let sig = (completion?["signoff"] as? [String: Any])?["signature"] as? [String: Any]
        XCTAssertEqual(sig?["photo"] as? String, "photos/completion-signature.png")

        let rehydrated = SyncPlanSanitizer.rehydrateInlinePhotos(stripped) { rel in "data:image/jpeg;base64,H(\(rel))" }
        let rc = (rehydrated["markup"] as? [String: Any])?["completion"] as? [String: Any]
        XCTAssertEqual((rc?["photos"] as? [[String: Any]])?[0]["photo"] as? String, "data:image/jpeg;base64,H(photos/completion-cp1.jpg)")
        XCTAssertEqual(((rc?["signoff"] as? [String: Any])?["signature"] as? [String: Any])?["photo"] as? String,
                       "data:image/jpeg;base64,H(photos/completion-signature.png)")
    }

    func testStripPricesHandlesCurrencyFormatsAndGst() {
        let s = SyncPlanSanitizer.stripPrices("Attend site. Budget A$1,450.00 or AUD 2.5k ($900 ex GST). Check bathroom.")
        XCTAssertFalse(s.contains("1,450"))
        XCTAssertFalse(s.contains("2.5k"))
        XCTAssertFalse(s.contains("$900"))
        XCTAssertTrue(s.contains("Attend site."))
        XCTAssertTrue(s.contains("Check bathroom."))
    }
}
