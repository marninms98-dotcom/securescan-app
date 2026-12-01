# Report template: the fixed order of every assessment report

Every initial (assessment) report has the same pages in the same order. Pages 2 and 3 are the report; the rest is the evidence behind them.

1. **Cover**: title, address, references, the hero marked-up photo, three key facts.
2. **Findings**: titled boxes, always these and always in this order: Inspection summary (label and value cells), Cause of damage, Findings (location, finding, reading), Affected materials (area, material, extent), Still to confirm.
3. **Recommendation and drying plan**: Recommended works (item, works, detail, by), Drying plan (plan with the proposed equipment beside a table of unit, type, location, purpose), Not included in our works.

Pages 2 and 3 use the house document style of the SecureSuite restoration quote: a dark bar with a spaced capital title over a ruled box, shaded label cells, ruled tables, square orange bullets. Entries are short, the way a tradesperson writes them: no full sentences where a phrase does, one fact per cell, the reading as a figure. Only the cause is prose, and it is two or three sentences.
4. **Marked-up photos** (docs/PHOTO-MARKUP.md), one to a page.
5. **Marked-up floor plan** (the location master for the evidence).
6. **Evidence**, two to a page: photo on the left, where it was taken on the plan on the right.
7. **Moisture readings**, removal schedule, site notes, method and limitations.

## The data behind pages 2 and 3: `markup.report.findings`

Structured fields only; the engine lays them out. A block with nothing in it prints "None recorded." and is never dropped.

```
findings: {
  cause:     { title, text, status },        // status: confirmed | reported | unconfirmed
  found:     [ { area, text, readings } ],   // room by room, with the key readings
  affected:  [ { area, material, extent } ],
  open:      [ text ],                       // still to confirm
  recommend: [ { step, text, by } ],         // by: SecureWorks, Plumber (by others), ...
  excluded:  [ text ],                       // match the quote's exclusions
  programme: [ { when, text } ],             // optional, printed under the drying plan
  dryingDays, quoteRef
}
```

Rules: state only what was seen, measured or reported, and say which. The cause carries its status. Extents are "about" figures when `report.indicativeRemovals` is on. The exclusions repeat the quote's. No prices in the report: it names the quote.

A report without `findings` falls back to the older "Summary of findings" page; new reports must fill it.

## Rendering

Lay out and print with the same typeface (the brand stack resolves to Helvetica Neue on Apple devices; a server render must load a Helvetica-metric font before `reportHTML` runs, or pages that fit on screen spill in print). Print from `reportHTMLFlat` (docs/PHOTO-MARKUP.md, PDFs).
