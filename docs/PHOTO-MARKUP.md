# Marked-up photos

The findings and the proposed works drawn on the site photo itself. This is the main way a SecureScan report
shows a wall: the insurer sees the real wall, not a model of it. The 3D cutaway stays for jobs with a real
LiDAR scan; without a scan it is left out (`report.include.isometric` and `roomPages` false).

## Data: `markup.photoMarkups[]`

```json
{ "id": "pm1", "title": "Laundry: wall backing onto the ensuite shower", "room": "Laundry",
  "caption": "Wall finish to be stripped back to brick to about 500 mm ...",
  "hero": true,
  "photo": "data:image/jpeg;base64,...", "size": [1178, 883],
  "shapes": [
    { "type": "zone", "kind": "removal", "points": [[0.37, 0.62], [0.55, 0.85], [0.55, 0.58], [0.37, 0.45]] },
    { "type": "line", "kind": "cut", "points": [[0.37, 0.45], [0.55, 0.58]], "label": "Cut line", "labelT": 0.5 },
    { "type": "line", "kind": "tide", "points": [[0.37, 0.52], [0.55, 0.69]] },
    { "type": "measure", "a": [0.2, 0.9], "b": [0.2, 0.6], "label": "500 mm" },
    { "type": "tag", "at": [0.38, 0.61], "value": "57%", "status": "wet", "text": "Corner at the shower head wall", "label": [0.18, 0.72] }
  ] }
```

- Every point is a fraction of the photo: 0..1 across, 0..1 down. `size` is the photo in pixels.
- `hero: true` puts that photo on the cover. Each entry also gets a page of its own after the floor plan.
- Zone kinds: `removal` (red wash, white hatch), `moisture` (blue wash). A removal zone is drawn soft-edged, as an indicative area with no hard outline, unless `exact: true`: the trade strips to dry material, so a proposal must not look like a measured boundary. Set `report.indicativeRemovals: true` so the cover, summary and schedule say so too. Line kinds: `cut` (dashed red), `tide` (solid blue).
- Tag `status`: `wet`, `elevated`, `dry` (readings, value as the meter shows), `source`, `cut`, `tide`, `note`.
  `label` is the centre of the card; leave it out and the card places itself clear of the other marks.
- Colours are the report's own (`C.removal`, `C.water`, the status colours); see MARKING.md D.

## Rules

1. Never mark a value that was not read. A tag's value is the meter's or the tape's; anything placed by eye is
   described as "about".
2. A reading is tagged on a photo only when that photo shows where it was taken (the meter, a mark on the wall,
   a fixture). Otherwise it goes in the readings table.
3. Crop the hero so the marked wall fills a good part of the frame.
4. One hero. Then one marked-up photo for each wall with works on it, and the wettest reading.

## Where the marks come from

- The iOS app: the AR view already knows where each reading, cut line and removal sits; a photo taken in the app
  saves its `photoMarkups` entry by projecting those marks into the photo (to build: `PhotoMarkupExport`).
- By hand or by an AI building the plan.json from site photos: place the points on the photo.

Rendering: `photoMarkupSVG(pm, maxW, maxH, uid)` in `web/editor.html`.

## PDFs

Soft (indicative) zones use an SVG mask and a blur. PDF viewers draw those differently: iOS drops the mask and floods the whole photo red. A PDF is therefore always printed from `SecureScan.reportHTMLFlat(kind)` (or after `flattenPhotoMarkups(document)`), which bakes each photo and its zones into one flat image. After printing, open the PDF itself (rasterise a page) and check the zones; do not check the on-screen page only.
