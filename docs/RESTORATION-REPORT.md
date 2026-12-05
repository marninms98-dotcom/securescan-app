# Restoration inspection report: the Butler standard, built in one command

Owner-approved on 4 Dec 2026 (Butler, SWRESTO-261800). Every restoration
inspection report goes to the builder in this form, whoever or whatever builds
it. The SecureSuite rulebook (`sw_read_rulebook`, restoration) points here.

## What the report is

About 10 A4 pages from the SecureScan report engine, always in this order:

1. Cover, with one marked-up photo (the hero) and three key facts.
2. Findings (inspection summary, cause, findings, affected materials, still to confirm).
3. Recommendation and drying plan (recommended works, the drying plan with the equipment, not included).
4. Three marked-up photos, one to a page: the wet wall, the source, the other side
   (`docs/PHOTO-MARKUP.md`). Marks follow the wall in perspective.
5. Marked-up floor plan.
6. One wall elevation with the moisture readings table (when there is a measured plan).
7. Reading photos: the meter display at each numbered reading.

Left out: 3D, room pages, unfolded rooms, evidence cards, removal schedule,
site notes, method page, prices. The report names the quote; it never prices.

## How to build one

```bash
git clone https://github.com/marninms98-dotcom/securescan-app
node securescan-app/tools/report/build-report.mjs plan.json "Restoration Report - SWRESTO-261800 - MLR-41649.pdf"
```

It needs Node 18+, Playwright (`npm i -g playwright` or a local install) and
Chrome (`/usr/bin/google-chrome`, `CHROME_PATH`, or `--chrome <path>`). It prints
`{ ok, pages, kinds, engine_errors }`. `ok: false` or any engine error means the
report is not ready.

The script fixes the page set, the wording rules and the print size. The plan
is the only thing that changes from job to job.

## The plan: what you fill in

Start from the capture exactly as the app saved it (`sw_get_scan_job` with the
job id; its plan, rooms, walls, readings, sources, photos and transcript). Keep
everything the app recorded. Each change you make goes in
`markup.buildLog.edits` as `{ change, basis }` so anyone can see what was
moved and why. Worked example: `tools/report/example-butler-SWRESTO-261800.plan.json`
(photos replaced by placeholders).

| Where | What |
|---|---|
| `address`, `jobRef` | Site address as the builder writes it (unit number included), our job number. |
| `markup.report.title` | `Water Damage Assessment`. |
| `markup.report.claimRef` | Builder claim ref and PO, e.g. `MLR-41649 / PO-66172`. |
| `markup.report.preparedBy` / `preparedFor` | `<trade>, SecureWorks Group` / the builder. |
| `markup.report.approximate` | `true` unless heights were read off a tape. Heights then print as "about". |
| `markup.report.notToScale` | `true` when there is no measured plan (no LiDAR scan, no traceable drawing). Dimensions, areas and the scale bar are removed, the plan says "Indicative layout, not to scale", and no elevation is drawn. |
| `markup.report.findings` | The structured findings (`docs/REPORT-TEMPLATE.md`): cause with its status, found, affected, open, recommend, excluded (the quote's exclusions), dryingDays. |
| `markup.readings` | One per meter reading: value, height (m), wall and position, note, and `photo` (the meter display). |
| `markup.photoMarkups` | Exactly three, the first with `hero: true`. |
| `markup.thresholds` | `{ damp: 10, wet: 20 }` (dry goal 10%, as on every report since Nollamara). |
| `markup.meter` | The meter used, e.g. `Ozito digital pin moisture meter`. |
| `markup.visits` | The attendance: date and who attended. |
| `markup.report.wording` | Optional `[from, to]` pairs for the engine's fixed words, e.g. `["Remove other", "Scrape paint and white set"]`. |
| `markup.report.readingPhotosIntro` | Optional: the line above the reading photos. |

Photos can be a file path (relative to the plan file), an https URL (the signed
links `sw_get_scan_job` returns) or a data URL. The script sizes each to 1600 px.

## Rules

- Never invent a reading, a dimension or a finding. A reading read off a meter
  photo is a reading; say so in its note. What was not measured is "not known"
  or goes under "Still to confirm".
- The cause says whether it is confirmed, reported or unconfirmed, and who
  repaired it. We never claim a repair we did not do.
- Moisture heights are not removal sizes. Strip-out extents are "about" and set
  on site against the meter.
- No dry reference reading taken: say so (the engine words it for you).
- The exclusions match the quote's exclusions.
- No prices, rates or hours anywhere in the report.

## Filing it

Put the PDF on the job as its report: `sw_create_upload_links` (one link),
upload with curl, `sw_attach_uploaded_files` with `doc_type: makesafe_report`,
then check the stored SHA-256 matches the file. Name it
`Restoration Report - <job number> - <builder ref>.pdf`.
