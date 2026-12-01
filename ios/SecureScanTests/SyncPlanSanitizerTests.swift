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
    }
}
