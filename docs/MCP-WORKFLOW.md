# SecureScan V2 — Field-to-Office & Claude / MCP Workflow

This document specifies the **V2 end-to-end restoration workflow** connecting field capture (iOS LiDAR, non-LiDAR manual walkthrough, and Web Editor) directly to **Claude chat and MCP servers** for automated generation of:

1. **Insurance Assessment Reports** (structured `markup.report.findings` + `markup.photoMarkups` + visual Plan/Elevation/3D moisture spread)
2. **Quotations** (AUD ex/inc GST with exact staggered equipment hire `unitDays`)
3. **Crew Scopes of Works** (price-free strip-out & equipment placement instructions)
4. **Invoices & Progress Claims** (initial, monitoring, and final drying completion)

---

## 1. Field Workflow — "Identify Source → Scrub → Confirm"

The fastest field workflow for restoration scopers separates **indicative spread** from **measured meter readings**:

1. **Mark the Water Source**
   - **iOS LiDAR Live Capture / Revisit:** Tap **Water source** and tag the leak origin (e.g. *Flexi hose burst under vanity*). After saving a Water Source, the capture HUD automatically advances to **Scrub** so the scoper can immediately sweep where the water travelled.
   - **Non-LiDAR Manual Walkthrough:** Record the job address, sketch rooms, and tag **Affected rooms** in one tap (writes `markup.affected` polygons tagged `indicative: true, method: 'scrub'`).
   - **Web Editor:** Place a **Water source** pin, then select **Area → Scrub (brush)** and drag smoothly across the affected floor areas. The editor converts the brush stroke into a clean, smoothed organic polygon (`indicative: true, method: 'scrub'`).

2. **Scrub Vague Moisture Spread**
   - On LiDAR devices, **Scrub** sweeps the phone over damp floor/wall surfaces to paint `moistureModel` strokes (and `markup.affected`).
   - `MoistureEngine` combines the water source, scoper scrub strokes, and any boundary/reading marks to solve `markup.moistureModel.solved`:
     - **`floors[]`**: outer polygons + `holes[]` (dry islands carved with `fill-rule="evenodd"`)
     - **`faces[]`**: per-wall `tideLine` height profiles (`[[alongM, heightM], ...]`)
     - **`totals`**: explicit provenance split (`measured`, `scoper`, `estimated`, `total`) for `floorM2`, `wallM2`, and `skirtingLm`
     - **`hints[]`**: suggested follow-up checks (e.g. adjacent rooms, cavity behind wet wall)

3. **Record Spot Meter Readings, Photos & Voice Notes**
   - Take comparative moisture readings (including at least one dry **Reference** reading), capture evidence photos, and speak observations naturally.
   - All visual outputs — **Floor Plan**, **Room Plans**, **Wall Elevations**, **Unfolded Room Nets**, **3D Cutaways**, **Cover**, **Summary / Findings**, and **Markdown Summary** — automatically render the scrubbed/modelled moisture spread alongside measured pins, with clear provenance labels.

---

## 2. Accessing Job Data from Claude / MCP

### Option A — Supabase (Cloud Synced Jobs)

Jobs synced from the iOS app live in `public.scan_jobs` with binary assets in the `scan-files` Storage bucket.

```sql
-- List recent synced jobs
SELECT id, address, job_ref, updated_at, revision,
       plan->'markup'->'moistureModel'->'solved'->'totals' AS moisture_totals
FROM public.scan_jobs
ORDER BY updated_at DESC
LIMIT 20;

-- Fetch a single job's full plan.json
SELECT id, address, job_ref, revision, plan
FROM public.scan_jobs
WHERE id = '<job-uuid>';
```

Binary assets (site photos, voice transcripts/audio, reference scans) are stored under:
- `scan-files/<job-uuid>/photos/<filename>.jpg`
- `scan-files/<job-uuid>/voice/<filename>.m4a`
- `scan-files/<job-uuid>/plan.json`

### Option B — Web Editor / Headless Export (`securescan.mcp.v2`)

From the Web Editor (**Export → More exports → MCP / Claude JSON (V2)**) or programmatically in Playwright / browser / Claude artifact:

```js
const payload = window.SecureScan.mcpExport();
const markdown = window.SecureScan.summaryMarkdown();
```

`SecureScan.mcpExport()` returns a clean, photo-blob-free JSON document (`schemaVersion: "securescan.mcp.v2"`) sized for LLM context windows (~5–25 KB instead of multi-MB base64 photos).

---

## 3. `securescan.mcp.v2` Schema Reference

```jsonc
{
  "schemaVersion": "securescan.mcp.v2",
  "exportedAt": "2026-12-02T04:12:00.000Z",
  "job": {
    "address": "30 Sample Cr",
    "jobRef": "CLM-1042",
    "createdAt": "2026-11-18T00:00:00.000Z",
    "planSource": "lidar",        // "lidar" | "drawing" | "manual"
    "meter": "Protimeter Surveymaster",
    "thresholds": { "damp": 15, "wet": 20 },
    "dryingGoal": { "value": 15, "label": "15%" },
    "brand": { "name": "SecureWorks WA", "tagline": "...", "contact": "...", "accent": "#F15A29" },
    "reportMeta": { "title": "...", "type": "initial", "preparedBy": "...", "preparedFor": "...", "claimRef": "...", "indicativeRemovals": true }
  },
  "visits": [
    { "id": "v1", "n": 1, "type": "initial", "label": "Initial", "date": "2026-11-18", "by": "Sam" }
  ],
  "rooms": [
    { "id": "r1", "name": "Bathroom", "areaM2": 6.42 }
  ],
  "waterSources": [
    { "id": "s1", "n": 1, "label": "Flexi hose under vanity", "type": "flexi_hose", "status": "confirmed", "room": { "id": "r1", "name": "Bathroom" }, "wallLetter": "A", "heightMm": 450, "source": "ar" }
  ],
  "moistureExtent": {
    "affectedAreas": [
      {
        "id": "a1", "n": 1, "label": "Affected area",
        "areaM2": 4.85,
        "indicative": true,
        "method": "scrub",         // "scrub" | "polygon"
        "rooms": [{ "roomId": "r2", "roomName": "Hallway", "areaM2": 4.85 }]
      }
    ],
    "totalMarkedAreaM2": 4.85,
    "moistureModel": {
      "hasSpread": true,
      "totals": {
        "floorM2": { "measured": 1.2, "scoper": 4.8, "estimated": 1.5, "total": 7.5 },
        "wallLiningM2": { "measured": 0.8, "scoper": 2.1, "estimated": 0.9, "total": 3.8 },
        "skirtingLm": { "measured": 1.4, "scoper": 4.2, "estimated": 1.0, "total": 6.6 }
      },
      "floorsByRoom": [{ "roomId": "r2", "roomName": "Hallway", "wetM2": 4.85 }],
      "wallsByFace": [{ "wallId": "w3", "wallLetter": "B", "side": "pos", "maxHeightM": 0.62 }],
      "hints": [{ "message": "Check cavity on opposite side of shared wall B" }],
      "suggestions": []
    },
    "disclaimer": "Scrubbed and modelled moisture zones are indicative guides for scoping and drying; confirm boundaries on site with meter readings."
  },
  "readings": [
    {
      "id": "rd1", "n": 1, "ref": "1", "room": { "id": "r1", "name": "Bathroom" }, "wallLetter": "A", "heightMm": 150,
      "material": "plasterboard", "value": 42, "status": "wet", "reference": false,
      "note": "Soft skirting", "photoFile": "photos/reading-1.jpg",
      "history": [{ "visit": "v1", "value": 42 }]
    }
  ],
  "dryingProgress": {
    "daysSinceFirst": 6,
    "counts": { "measured": 7, "total": 7, "down": 6, "level": 1, "up": 0, "atGoal": 6 }
  },
  "equipment": [
    { "id": "eq1", "code": "DH", "type": "dehumidifier", "label": "DH-01", "room": { "id": "r2", "name": "Hallway" }, "status": "removed", "placedVisit": "v1", "removedVisit": "v3", "daysOnSite": 5, "note": "" }
  ],
  "removals": {
    "wall": [{ "id": "rm1", "ref": "X1", "item": "plasterboard", "room": { "id": "r1", "name": "Bathroom" }, "wallLetter": "A", "lengthM": 2.2, "bandMm": 1200, "areaM2": 2.64, "status": "proposed", "note": "" }],
    "floor": [],
    "totalWallLm": 2.2,
    "totalAreaM2": 2.64
  },
  "notes": [
    { "id": "n1", "t": "2026-11-18T09:14:00Z", "visit": "v1", "source": "voice", "text": "Water tracked under hallway door into bedroom carpet." }
  ],
  "photoMarkups": [
    { "title": "Vanity wall", "room": "Bathroom", "hero": true, "caption": "...", "shapeCount": 4 }
  ],
  "commercial": {
    "pricesVisible": true,
    "currency": "AUD",
    "gstRate": 0.1,
    "validDays": 30,
    "terms": "...",
    "lines": [
      {
        "no": 1, "id": "s1", "autoKey": "equipment:airMover", "desc": "Air mover hire",
        "qty": 3, "unit": "unit", "days": 4,
        "unitDays": 10,             // exact sum across staggered unit removals (e.g. 4 + 4 + 2 = 10, NOT 3 × 4 = 12)
        "perUnit": [{ "id": "eq2", "label": "AM-01", "days": 4 }, { "id": "eq3", "label": "AM-02", "days": 4 }, { "id": "eq4", "label": "AM-03", "days": 2 }],
        "include": true,
        "rateExGst": 45, "amountExGst": 450,  // null when pricesVisible === false
        "refs": ["eq2", "eq3", "eq4"]
      }
    ],
    "totals": { "subtotalExGst": 2782.36, "gst": 278.24, "totalIncGst": 3060.6 } // null when pricesVisible === false
  },
  "reportFindingsDraft": {
    "cause": { "title": "Flexi hose under vanity", "status": "confirmed", "text": "" },
    "found": [{ "area": "Bathroom, Wall A", "text": "Wet plasterboard reading at 150 mm", "readings": "1 (42%)" }],
    "affected": [{ "area": "Hallway", "material": "Floor / affected zone", "extent": "4.85 m² (indicative)" }],
    "recommend": [{ "step": "Remove plasterboard", "text": "Bathroom, Wall A — 2.2 lm (2.64 m²)", "by": "Restoration" }],
    "open": ["Check cavity on opposite side of shared wall B"],
    "excluded": [],
    "programme": [],
    "dryingDays": null,
    "quoteRef": "CLM-1042"
  }
}
```

> **Privacy & Crew-Phone Safety:** When `pricesVisible === false` (trade/crew accounts), `commercial.lines[].rateExGst`, `commercial.lines[].amountExGst`, and `commercial.totals` are automatically redacted to `null`.

---

## 4. Turning V2 Data into Business Documents with Claude / MCP

### A. Generate a Structured Insurance Assessment Report

1. Fetch the job via MCP (`securescan.mcp.v2` JSON or `public.scan_jobs.plan` + `summaryMarkdown()`).
2. Prompt Claude to populate `plan.markup.report.findings`:
   - `cause`: `{ title, status: "confirmed" | "reported" | "unconfirmed", text }`
   - `found[]`: `[{ area, text, readings }]`
   - `affected[]`: `[{ area, material, extent }]` (distinguishing measured readings from scrubbed/modelled indicative spread)
   - `recommend[]`: `[{ step, text, by }]`
   - `programme[]`: `[{ when, text }]`
   - `open[]` and `excluded[]`
3. Write `plan.markup.report.findings` back to `public.scan_jobs.plan` (or load into `web/editor.html` via `SecureScan.load(plan)`).
4. Render the final print-ready PDF via `await SecureScan.reportHTMLFlat('initial')` (which embeds all drawings, moisture spread overlays, flattened photo markups, and CSP-clean tables).

### B. Generate a Quotation (AUD ex/inc GST)

1. Read `commercial.lines` and `commercial.totals` from `mcpExport()`.
2. Notice `unitDays` and `perUnit` on equipment lines: staggered removals are already calculated accurately per machine so clients are never overcharged when one air mover is pulled early.
3. Apply your company rate card to any unpriced line (`rate == null`) by updating `plan.markup.scope.lines` or mapping into your quoting / Xero / ServiceM8 / Simpro MCP server.
4. Export the visual customer quotation PDF with `await SecureScan.reportHTMLFlat('quote')`.

### C. Generate a Price-Free Crew Scope of Works

1. Call `SecureScan.setPricesVisible(false)` or `await SecureScan.reportHTMLFlat('scope')`.
2. Every removal tag (`X1`, `F1`) and equipment code (`D1`, `AM1`) links to the floor plan and 3D room cutaways with **zero rates or dollar figures**.

### D. Generate an Invoice / Progress Claim

1. Read `commercial.lines` + `visits` + `dryingProgress` + `removals` (filtering `done: true` for completed works or using actual `daysOnSite` for equipment).
2. Map each line directly into your accounting MCP (e.g. Xero `create_invoice` with `LineAmountTypes: "Exclusive"`, `TaxType: "OUTPUT"`, `CurrencyCode: "AUD"`):
   - **Description:** `line.desc` + room/tag references (`line.refs`)
   - **Quantity:** `line.unitDays ?? line.qty` (for equipment hire, bill exact `unitDays`; for area/linear/visit items, bill `line.qty`)
   - **UnitAmount:** `line.rate`
   - **Reference:** `job.jobRef || job.address`

---

## 5. Domain Guardrails for AI-Generated Reports

When prompting Claude to draft insurance reports, scopes, or quotes from SecureScan V2 data:
- **Never present modelled or scrubbed areas as laboratory measurements.** Always preserve the provenance distinction (`measured` vs `scrubbed / scoper` vs `estimated / model`).
- **Never treat threshold bands (`15% / 20%`) as an industry standard.** Meter readings are comparative; cite reference readings (`reference: true`) alongside elevated/wet points.
- **Never expose pricing on crew scopes.** Check `commercial.pricesVisible` before including rates or totals.
