# Site walk-through

For any iPhone (no LiDAR) and for adding photos, readings and voice notes to a
scanned job. Screens: `Scan/ManualWalkthroughView.swift` (home),
`SiteCameraView.swift`, `EntryEditor.swift`, `PlacePhotosView.swift`,
`Job/FinishJobSheet.swift`. State: `Scan/WalkthroughModel.swift`. Document
changes (pure, tested in `WalkthroughTests.swift`): `Core/WalkthroughLog.swift`,
`WallKeeper.swift`, `JobReadiness.swift`.

## Why (first real job, 4 Dec 2026)

One visit, no LiDAR: 16 of its 17 meter photos were saved with no number, all at
the same dummy spot, because each photo went through a form and the rooms were
added an hour after the photos. The office typed the numbers off the pictures.

## Rules

- **A photo is kept the moment it is taken.** The number, room, height and note
  follow. A meter photo with no number is `kind: "photo"`, `needsValue: true`:
  never lost, never counted as a reading, and on the to-do list.
- **The camera stays open.** Meter: shutter, number on big keys, Save, live again.
  Photo and Damage: one tap. The volume buttons press the shutter.
- **Rooms by name first, on the plan later.** `room` holds the name; when a room
  of that name is added its photos move into it (`WalkthroughLog.rehome`) until
  they are pinned.
- **Pinning** (`placed: true`): a tap within 0.6 m of a wall lands on that wall
  (`wallId`, `wallT`, `side`), so the elevation and readings table work.
- **A LiDAR plan is never rebuilt here.** With no hand-made rooms the scanned
  walls and rooms are left exactly as they are.
- **Adding a room keeps wall ids** where the wall is still there; marks on a wall
  that was split follow their spot, and a strip-out across the split becomes two.
- **plan.json is changed through `PlanFile`** (one queue). Never read, change and
  write it by hand.
- **"The office has it"** shows only when everything on the phone for the job is on
  SecureSuite (`SyncCenter.isUpToDate`), not just when an upload finished.

## Fields added to `markup.readings[]` / `markup.sources[]`

`tag` (`meter`, `overview`, `source`, `damage`, `builderPlan`), `room` (name),
`userNote` (what was typed; `note` / `label` is what is shown), `needsValue`,
`placed`, and on sources `cause`. Older plans don't have them.

## Trying it without a phone

Debug simulator builds: `SECURESCAN_PREVIEW=walkthrough`, `walkthrough-empty`,
`walkthrough-number`, `walkthrough-place`, `walkthrough-finish`, `sitecamera`,
`sitecamera-number`, `sitecamera-source`. The workflow input
`run_walkthrough_shots` takes a picture of each.
