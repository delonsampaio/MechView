# M2: Automatic VIN search after a report finishes (short design)

Status: approved by the owner 2026-12-20 ("yes"), after the slice 1b phone tests passed. Small change on top of `docs/superpowers/specs/2026-12-19-m2-vin-capture-design.md`.

## Intent
A mechanic who shows the VIN plate or door-jamb sticker in the walkaround should not have to remember to tap Scan VIN, then Find VIN in video. When a run finishes, the app searches the ORIGINAL video for a VIN in the background and offers what it finds for review. It never fills in the VIN field and never looks anything up on its own: the mechanic still picks a candidate and taps Look up.

## Goals
- Start the existing on-device video search automatically, once, right after a run finishes.
- A quiet line on the report's vehicle card says what is happening and when a VIN was found.
- Reuse everything built in slice 1b (VideoVINFinder, VINScanViewModel candidates, the sheet's candidate list and "Barcode"/"Verify characters" labels).

## Non-goals / anti-goals
- No "already searched" flag and no candidates saved to disk. Candidates stay in memory only (slice 1b privacy rule: only the VIN the mechanic confirms is saved, in `vehicle.json`).
- No search every time a report is opened (battery, repeated work). Reports opened from Home, and older reports, use the manual "Find VIN in video".
- No auto-fill of the VIN field, no auto look-up, no auto-pick even for a barcode hit.
- No change to the extractor, tiers, sampling or the manual flow.

## Approaches considered
1. **On arrival from Processing, in memory (chosen).** RootView remembers which run IDs just finished (`onFinished`); the report starts the search once for such a run when no VIN is saved. No storage, no repeat scans. Cost: if the app is killed before the report is opened, no automatic search happens (the manual button still works).
2. A final pipeline stage that persists "VIN candidates" in the run folder. Rejected: stores unconfirmed VINs on disk, which slice 1b ruled out, and adds a pipeline stage and schema for little gain.
3. Search every time a report without a VIN is opened. Rejected: repeated work and battery for videos that never show a VIN.

## Behavior
- Trigger: the report is shown for a run that came from `onFinished` (not `onOpenReport`, not from Home), the vehicle has no saved VIN, the scan model can search the video (`canFindInVideo`), and no scan is already running. Consumed once per run per app launch.
- Runs `VINScanViewModel.findInVideo()` after the report, vehicle record and scan source have loaded. Leaving the report cancels it. Opening the sheet while it runs shows the sheet's existing searching state (the sheet's own actions keep the "ignored while busy" rule); closing the sheet cancels a search still running (existing behavior of the sheet's dismiss).
- Vehicle card line (id `report.vinSearchStatus`):
  - while searching: "Searching the video for a VIN…" with a small spinner;
  - candidates exist with a valid check digit (any tier except checksum-mismatch only): "VIN found in video. Tap to review." Tapping opens the vehicle sheet, whose candidate list is already filled;
  - no candidates, only mismatch guesses, a failed search, or a cancelled search: no line (silent; the manual flow remains).
- The line disappears once a VIN is saved or the mechanic picks a candidate.

## Constraints
- Swift 6 strict concurrency, zero third-party SDKs, no network (the search is on-device Vision), US English copy, calm factual tone.
- All existing accessibility identifiers unchanged; the new line adds `report.vinSearchStatus`.
- Nothing logged or persisted about recognized text; the existing constant logger line is the only log.

## Left to the builder
Where the "fresh run" set lives (RootView `@State` is the intended place), the exact view-model property that decides the line's text, and the fixture/UI test shape.
