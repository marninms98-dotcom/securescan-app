//
//  FakeCloud.swift
//  SecureScan
//
//  Debug builds only: SECURESCAN_FAKE_CLOUD shows the sync screens in the
//  simulator without a backend (CI screenshots). Nothing here touches the
//  network or the Keychain.
//
//    SECURESCAN_FAKE_CLOUD=1             signed in; job cards show every sync
//                                        state; "On SecureSuite" lists 3 jobs
//    SECURESCAN_FAKE_CLOUD=signin        the first-launch sign-in screen
//    SECURESCAN_FAKE_CLOUD=signin-error  the same, after a wrong password
//    SECURESCAN_FAKE_PICKER=1 | search | linked   (with SECURESCAN_PREVIEW=newjob)
//                                        opens the job picker / with a search
//                                        typed / with a job already picked
//

import Foundation

/// Kept in Release builds only as a type (always nil there).
enum FakeCloudMode: String {
    case signedIn = "1"
    case signIn = "signin"
    case signInError = "signin-error"
}

#if DEBUG
@MainActor
enum FakeCloud {
    static var mode: FakeCloudMode? {
        ProcessInfo.processInfo.environment["SECURESCAN_FAKE_CLOUD"].flatMap(FakeCloudMode.init(rawValue:))
    }

    static var picker: String? { ProcessInfo.processInfo.environment["SECURESCAN_FAKE_PICKER"] }

    static let profile = SyncProfile(userID: "6b1f3c2e-0d4a-4c55-9a51-2f7d1e8b9c10", email: "jordan.lee@example.com",
                                     name: "Jordan Lee", role: "admin", orgID: "2c9a4f3e-7b61-4d2a-8e0f-5a3b1c9d7e42")

    static func apply(_ mode: FakeCloudMode, to center: SyncCenter) {
        switch mode {
        case .signedIn:
            center.setFake(signedIn: true, profile: profile, cloudJobs: cloudOnly, showSignIn: false)
        case .signIn, .signInError:
            center.setFake(signedIn: false, profile: nil, cloudJobs: [], showSignIn: true)
        }
    }

    static func signIn(_ mode: FakeCloudMode, center: SyncCenter) -> String? {
        if mode == .signInError { return SyncWords.signIn(.http(400, "Invalid login credentials")) }
        center.setFake(signedIn: true, profile: profile, cloudJobs: cloudOnly, showSignIn: false)
        return nil
    }

    /// Every state once, by the seeded jobs' refs (SECURESCAN_SEED=jobs).
    static func status(for id: UUID) -> SyncStatus {
        guard SyncCenter.shared.signedIn else { return .signedOut }
        let ref = JobStore.shared.jobs.first(where: { $0.id == id })?.jobRef ?? ""
        let hour: TimeInterval = 3600
        switch ref {
        case "DEMO": return .synced(Date().addingTimeInterval(-0.4 * hour))
        case "CLM-20417": return .syncing("Uploading 3 of 12")
        case "AAMI-55821": return .signedOut
        case "QBE-7731902": return .error("A file is too big to upload")
        case "HOL-88213": return .pending
        case "SUN-55120": return .offline
        default: return .synced(Date().addingTimeInterval(-2 * hour))
        }
    }

    private static var links: [UUID: SecureSuiteLink] = [:]

    static func link(for id: UUID) -> SecureSuiteLink? {
        if let l = links[id] { return l }
        let ref = JobStore.shared.jobs.first(where: { $0.id == id })?.jobRef ?? ""
        if ref == "DEMO" || ref == "CLM-20417" { return SecureSuiteLink(job: secureSuiteJobs[0]) }
        return nil
    }

    static func setLink(_ job: SecureSuiteJob?, for id: UUID) {
        links[id] = job.map { SecureSuiteLink(job: $0) }
    }

    private static func days(_ n: Double) -> Date { Date().addingTimeInterval(-n * 86_400) }

    static let secureSuiteJobs: [SecureSuiteJob] = [
        SecureSuiteJob(id: "a1000000-0000-4000-8000-000000002418", jobNumber: "SW-2418", status: "in_progress", type: "Water damage",
                       clientName: "Dana Whitfield", siteAddress: "14 Kingsway", siteSuburb: "Wangara", createdAt: days(0.2)),
        SecureSuiteJob(id: "a1000000-0000-4000-8000-000000002417", jobNumber: "SW-2417", status: "scheduled", type: "Water damage",
                       clientName: "Raj & Priya Natarajan", siteAddress: "Unit 4/118 Wanneroo Road", siteSuburb: "Madeley", createdAt: days(0.9)),
        SecureSuiteJob(id: "a1000000-0000-4000-8000-000000002415", jobNumber: "SW-2415", status: "quoted", type: "Mould",
                       clientName: "Strata Plan 41207", siteAddress: "7 Marri Road", siteSuburb: "Madeley", createdAt: days(1.6)),
        SecureSuiteJob(id: "a1000000-0000-4000-8000-000000002412", jobNumber: "SW-2412", status: "lead", type: "Water damage",
                       clientName: "Tom Ferreira", siteAddress: "3 Ocean Reef Road", siteSuburb: "Ocean Reef", createdAt: days(2.3)),
        SecureSuiteJob(id: "a1000000-0000-4000-8000-000000002409", jobNumber: "SW-2409", status: "on_hold", type: "Make safe",
                       clientName: "Kingsway Medical Centre", siteAddress: "61 Kingsway", siteSuburb: "Madeley", createdAt: days(3.1)),
        SecureSuiteJob(id: "a1000000-0000-4000-8000-000000002401", jobNumber: "SW-2401", status: "complete", type: "Water damage",
                       clientName: "Helen O'Brien", siteAddress: "22 Hepburn Avenue", siteSuburb: "Hillarys", createdAt: days(6.0)),
        SecureSuiteJob(id: "a1000000-0000-4000-8000-000000002396", jobNumber: "SW-2396", status: "invoiced", type: "Water damage",
                       clientName: "Mark & Leanne Doyle", siteAddress: "5 Banksia Terrace", siteSuburb: "Kensington", createdAt: days(9.0)),
        SecureSuiteJob(id: "a1000000-0000-4000-8000-000000002390", jobNumber: "SW-2390", status: "cancelled", type: "Mould",
                       clientName: "Sam Kowalski", siteAddress: "40 Alexander Drive", siteSuburb: "Landsdale", createdAt: days(12.0)),
    ]

    // MARK: Client forms (SECURESCAN_PREVIEW=clientforms...)

    /// The server's own wording (copied from secureworks-backend job_waivers.ts), with made-up job details.
    static let clientForms = ClientFormsState(
        jobNumber: "SW-2418", clientName: "Dana Whitfield", clientPhone: "0400 000 000",
        siteAddress: "14 Kingsway, Wangara",
        templates: clientFormTemplates,
        roles: ClientForms.defaultRoles,
        signed: [
            ClientFormSigned(id: "f1000000-0000-4000-8000-000000000001", type: "restoration_equipment",
                             title: "Restoration Equipment & Structural Drying Waiver", signerName: "Dana Whitfield",
                             signedAt: days(1), pdfURL: nil, byLink: false),
        ],
        links: [
            ClientFormLink(id: "f2000000-0000-4000-8000-000000000001", type: "invasive_access", status: "pending",
                           url: URL(string: "https://example.com/sign?t=demo"), expiresAt: Date().addingTimeInterval(6 * 86_400)),
        ])

    static let linkMade = ClientFormLinkMade(
        url: URL(string: "https://example.com/sign?t=demo")!,
        message: "Hi Dana, it's Jordan from SecureWorks Group. Please read and sign the Authority to Proceed, Remove and Dispose for 14 Kingsway, Wangara here: https://example.com/sign?t=demo",
        clientPhone: "0400 000 000", expiresAt: Date().addingTimeInterval(7 * 86_400))

    static let clientFormTemplates: [ClientFormTemplate] = [
        ClientFormTemplate(type: "authority_to_proceed", title: "Authority to Proceed, Remove and Dispose", shortLabel: "Authority to Proceed",
                           summary: "The insured owner authorises access, invasive drying and removal of items that cannot be saved. The insured and the technician both sign. Use it every time we do invasive drying.",
                           requiresNotes: false, requiresTechnicianSignature: true,
                           notesPlaceholder: "Optional: rooms affected, what will be lifted or opened, items to be removed.",
                           clauses: [
                            "I am the insured owner of the property, or the owner's authorised representative, and I give SecureWorks Group access to the property to carry out the restoration works for this claim.",
                            "I authorise SecureWorks Group to carry out any invasive works needed to dry, remediate or restore the property, such as lifting floor coverings, removing skirting or cabinetry, and opening wall, ceiling or floor linings.",
                            "I authorise SecureWorks Group to remove and dispose of any contents, fixtures or building materials that cannot be saved.",
                            "I am able to give this authority and I know of nothing that prevents me from giving it. A tenant or occupant who is not the owner cannot sign this form.",
                            "I understand my insurer may not yet have approved the claim, and that removing and disposing of items does not mean the claim has been accepted.",
                            "A list of the items removed will be given to my insurer, and a sample of any removed carpet or floor covering will be kept to show its quality, style and colour.",
                           ]),
        ClientFormTemplate(type: "restoration_equipment", title: "Restoration Equipment & Structural Drying Waiver", shortLabel: "Drying Equipment",
                           summary: "Covers power use, operating noise, keeping equipment switched on, and drying timeframes.",
                           requiresNotes: false, requiresTechnicianSignature: false,
                           notesPlaceholder: "Optional: list rooms, equipment placed, or any client requests.",
                           clauses: [
                            "I authorise SecureWorks Group to install, run, and monitor structural drying and dehumidification equipment (including air movers, dehumidifiers, and cavity drying equipment) at the property.",
                            "I acknowledge that drying equipment uses household mains electricity and generates continuous operating noise and warm airflow while running.",
                            "I agree not to switch off, unplug, relocate, cover, or tamper with installed drying equipment without first contacting SecureWorks Group. Switching equipment off may extend drying time, require additional site visits, or affect drying results.",
                            "I acknowledge that drying timeframes depend on building materials, ambient conditions, and hidden moisture, and that follow-up moisture monitoring visits are required before equipment is removed.",
                            "I will take reasonable care of SecureWorks Group equipment left on site and advise the office immediately if any unit trips power, leaks, or stops operating.",
                           ]),
        ClientFormTemplate(type: "invasive_access", title: "Invasive Access & Strip-Out Authorisation", shortLabel: "Invasive Access",
                           summary: "Authorises removing wardrobes, carpet, skirting, or wall linings to access and dry affected areas.",
                           requiresNotes: false, requiresTechnicianSignature: false,
                           notesPlaceholder: "Optional: describe the exact wardrobe, wall, floor covering, or fixture being accessed.",
                           clauses: [
                            "I authorise SecureWorks Group to carry out invasive access, removal, or strip-out works required to inspect, dry, or make safe the affected area (such as removing built-in cabinetry or wardrobes, lifting floor coverings, removing skirting boards, or opening wall, ceiling, or floor linings).",
                            "I acknowledge that removing fixed joinery, tiles, trims, floor coverings, or wall linings may cause incidental damage to adjoining paint, plaster, silicone, or older fixtures even when reasonable care is taken.",
                            "I acknowledge that reinstatement, repainting, re-tiling, or replacement of removed fixtures is not included in emergency attendance or drying works unless separately quoted and approved.",
                            "I acknowledge that further hidden moisture, mould, structural defects, or non-compliant building work may be uncovered once the area is opened, and any additional works will be documented and quoted separately.",
                           ]),
        ClientFormTemplate(type: "refusal_of_works", title: "Refusal of Recommended Works / Client Direction Disclaimer", shortLabel: "Refusal of Works",
                           summary: "Records when a client declines recommended drying, strip-out, or repair steps.",
                           requiresNotes: false, requiresTechnicianSignature: false,
                           notesPlaceholder: "Recommended: note exactly which recommended works the client declined.",
                           clauses: [
                            "SecureWorks Group has explained the recommended inspection, access, strip-out, drying, or repair works for this site and the risks of not carrying them out.",
                            "By my own direction, I have instructed SecureWorks Group not to proceed with some or all of the recommended works, as recorded in the site notes below.",
                            "I acknowledge that declining or delaying recommended works may lead to ongoing moisture retention, secondary water damage, swelling, structural deterioration, odour, or microbial (mould) growth.",
                            "I release SecureWorks Group from responsibility for secondary damage, incomplete drying, or further deterioration arising from my decision to decline or restrict the recommended works.",
                           ]),
        ClientFormTemplate(type: "general_waiver", title: "General On-Site Job Waiver", shortLabel: "General Waiver",
                           summary: "For any job-specific client acknowledgement or site instruction (requires site notes).",
                           requiresNotes: true, requiresTechnicianSignature: false,
                           notesPlaceholder: "Required: clearly describe what is being waived or authorised on site.",
                           clauses: [
                            "I confirm that I am authorised to give site instructions and sign this waiver for the property named on this job.",
                            "I acknowledge the site-specific conditions, access limitations, or client directions recorded in the site notes below.",
                            "I authorise SecureWorks Group to proceed strictly in accordance with the recorded site notes and acknowledge that SecureWorks Group is not responsible for pre-existing defects or outcomes arising from the conditions noted below.",
                           ]),
    ]

    static let cloudOnly: [CloudScanJob] = [
        CloudScanJob(id: UUID(uuidString: "C0FFEE00-0000-4000-8000-000000000001")!, title: "22 Moreing Rd, Attadale, WA",
                     siteAddress: "22 Moreing Rd, Attadale, WA", revision: 7, updatedAt: Date().addingTimeInterval(-2 * 3600),
                     jobNumber: "SW-2413", clientName: "Alicia Romano"),
        CloudScanJob(id: UUID(uuidString: "C0FFEE00-0000-4000-8000-000000000002")!, title: "5 Banksia Tce, Kensington, WA",
                     siteAddress: "5 Banksia Tce, Kensington, WA", revision: 12, updatedAt: Date().addingTimeInterval(-26 * 3600),
                     jobNumber: "SW-2396", clientName: "Mark & Leanne Doyle"),
        CloudScanJob(id: UUID(uuidString: "C0FFEE00-0000-4000-8000-000000000003")!, title: "Unit 9/31 Cedric St, Stirling, WA",
                     siteAddress: "Unit 9/31 Cedric St, Stirling, WA", revision: 3, updatedAt: Date().addingTimeInterval(-4 * 86_400),
                     jobNumber: nil, clientName: nil),
    ]
}
#endif
