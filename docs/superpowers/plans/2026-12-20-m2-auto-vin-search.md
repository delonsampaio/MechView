# Automatic VIN Search Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a run finishes and the mechanic opens its report, search the original video for a VIN in the background and show a quiet line on the vehicle card; the mechanic still picks a candidate and taps Look up.

**Architecture:** `VINScanViewModel` gets a computed `cardLine` and one entry point `searchVideoAutomatically(hasSavedVIN:)` that reuses `findInVideo()`. `RootView` remembers which runs just finished; `ReportView` starts the search once for such a run and cancels it when the report goes away; `VehicleReportCard` shows the line.

**Tech Stack:** Swift 6 strict concurrency, SwiftUI, Swift Testing, XCUITest fixtures. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-20-m2-auto-vin-search-design.md` (also read `docs/superpowers/specs/2026-12-19-m2-vin-capture-design.md` for the privacy rules).

## Global Constraints
- Swift 6 language mode, zero third-party SDKs, US English copy, calm factual tone (the app never diagnoses).
- Candidates stay in memory only; nothing about the search is persisted or logged. No change to `VideoVINFinder`, the extractor, tiers or sampling.
- Never auto-fill the VIN field, never auto look-up, never auto-pick.
- Every existing accessibility identifier is unchanged; the one new id is `report.vinSearchStatus`.
- Exact copy: searching = `Searching the video for a VIN…` ; found = `VIN found in video. Tap to review.`
- Tests: one `xcodebuild`/`swift test` at a time; `ps aux | grep -E "xcodebuild|swift-test|XCTRunner"` empty and `xcrun simctl shutdown all` before each; simulator id `3C7D4B7A-F035-4AD7-89FF-B08256AF2516`; `-parallel-testing-worker-count 2`; run full-bundle runs as `script -q <log> xcodebuild ...`; kill a run with 0% CPU and no output for 10 minutes and rerun once. Never commit or revert `MechView.xcodeproj/project.pbxproj`. Small local commits on branch `m2-auto-vin`; do not push or merge.

## Review Focus
- A VIN is already saved for the run: no search starts (and no line shows).
- The mechanic opens the sheet and starts a manual search before the automatic one begins: the automatic one must not start a second search or wipe candidates (`begin` already ignores while busy; the new method must also not start when candidates or a result already exist).
- The mechanic leaves the report mid-search: the search is cancelled and nothing is published afterwards.
- The search finds nothing, fails, or finds only check-digit-mismatch guesses: no line, no error text.
- A candidate is picked (the sheet calls `reset()`): the line disappears.

---

### Task 1: VINScanViewModel: card line and automatic entry point

**Files:**
- Modify: `MechView/Screens/VINScanViewModel.swift`
- Test: `MechViewTests/VINScanViewModelTests.swift` (reuse its private fakes `ScanReader`, `ScanFinder`, `ScanGate`, `makeModel`, `waitUntil`)

**Interfaces:**
- Produces (used by Tasks 2 and 3):
  - `enum CardLine: Equatable { case searching, found }` nested in `VINScanViewModel`
  - `var cardLine: CardLine? { get }` (main actor)
  - `nonisolated static let searchingLineText = "Searching the video for a VIN\u{2026}"`
  - `nonisolated static let foundLineText = "VIN found in video. Tap to review."`
  - `func searchVideoAutomatically(hasSavedVIN: Bool) async`

- [ ] **Step 1: Write the failing tests** (in `VINScanViewModelTests`, with a temp file as the original video so `canFindInVideo` is true; copy how the existing `findInVideo` tests build `video:`/`duration:`):
  - `automaticSearchRunsOnceWhenIdleWithVideoAndNoSavedVIN`: finder returns `[barcode candidate]`; after `await model.searchVideoAutomatically(hasSavedVIN: false)`: `finder.callCount == 1`, `model.candidates.map(\.vin) == [honda]`, `model.cardLine == .found`.
  - `automaticSearchDoesNothingWhenAVINIsSaved`: `hasSavedVIN: true` → `finder.callCount == 0`, `cardLine == nil`.
  - `automaticSearchDoesNothingWithoutAnOriginalVideo`: `video: nil` → `callCount == 0`.
  - `automaticSearchDoesNothingWhenBusyOrAlreadyHoldingResults`: start a manual `findInVideo()` parked on a `ScanGate`; call `searchVideoAutomatically(hasSavedVIN: false)` → finder still called once; open the gate, finish; call it again → still one call (results exist, so it does not rerun).
  - `cardLineIsSearchingWhileSearchingAndFoundAfterwards`: gate-parked finder → `cardLine == .searching` (after `waitUntil { model.phase != .idle }`), open gate → `.found`.
  - `cardLineIsNilForNoResultFailureMismatchOnlyAndAfterReset`: no candidates → nil; finder throws → nil; result `[VINCandidate(vin: …, tier: .checksumMismatchNearVIN, …)]` only → nil; after a found result, `reset()` → nil; a result with one mismatch and one `.textValid` → `.found`.
  - `cancelDuringAutomaticSearchPublishesNothing`: gate-parked, `cancel()`, open gate → `candidates.isEmpty`, `cardLine == nil`.
- [ ] **Step 2: Run** `-only-testing:MechViewTests/VINScanViewModelTests`: Expected: FAIL (symbols missing).
- [ ] **Step 3: Implement** in `VINScanViewModel.swift`: `cardLine` returns `.searching` when `phase` is `.searchingVideo`; `.found` when `phase == .results` and `candidates.contains { $0.tier != .checksumMismatchNearVIN }`; otherwise nil. `searchVideoAutomatically(hasSavedVIN:)` returns immediately unless `!hasSavedVIN && phase == .idle && candidates.isEmpty && canFindInVideo`, then `await findInVideo()`.
- [ ] **Step 4: Run** the same group: Expected: PASS.
- [ ] **Step 5: Commit** `git add MechView/Screens/VINScanViewModel.swift MechViewTests/VINScanViewModelTests.swift && git commit -m "VINScanViewModel: card line and automatic video search entry point"`.

### Task 2: Wire the trigger: RootView and ReportView

**Files:**
- Modify: `MechView/Screens/RootView.swift`, `MechView/Screens/ReportView.swift`

**Interfaces:**
- Consumes: `VINScanViewModel.searchVideoAutomatically(hasSavedVIN:)` (Task 1), `RunScanSource.scan`, `VehicleViewModel.savedVIN`.
- Produces: `ReportView.init(..., searchesForVINOnOpen: Bool = false, onAutoSearchStarted: @escaping () -> Void = {})`.

- [ ] **Step 1: RootView**: add `@State private var freshRuns: Set<UUID> = []`. In the `.processing` destination, `onFinished` inserts the run id into `freshRuns` before calling `showReport` (`onOpenReport` does not). In the `.report(let id)` destination pass `searchesForVINOnOpen: freshRuns.contains(id)` and `onAutoSearchStarted: { freshRuns.remove(id) }`.
- [ ] **Step 2: ReportView**: store the two new init parameters. In `.task`, after `await report` and `await scanInfo`, add: if `searchesForVINOnOpen`, `model.phase == .loaded`, `!Task.isCancelled`, `let scan = scanSource?.scan`: call `onAutoSearchStarted()`, then `await scan.searchVideoAutomatically(hasSavedVIN: vehicle?.savedVIN != nil)`. Add `.onDisappear { scanSource?.scan?.cancel() }` on the report view itself (the view that owns the sheet; it is not the sheet content, so the camera presentation does not trigger it).
- [ ] **Step 3: Build** `xcodebuild build ...` with the simulator id: Expected: BUILD SUCCEEDED.
- [ ] **Step 4: Run** `-only-testing:MechViewTests` (2 workers): Expected: all pass.
- [ ] **Step 5: Commit** `git add MechView/Screens/RootView.swift MechView/Screens/ReportView.swift && git commit -m "Start the VIN search when a finished run's report opens"`.

### Task 3: Vehicle card line, UI test, docs

**Files:**
- Modify: `MechView/Screens/VehicleSheet.swift` (`VehicleReportCard`), `MechView/Screens/ReportView.swift` (pass the scan model to the card), `MechViewUITests/UITests.swift`, `docs/ROADMAP.md`, `docs/VALIDATION.md`

**Interfaces:**
- Consumes: `VINScanViewModel.cardLine`, `searchingLineText`, `foundLineText` (Task 1).
- Produces: `VehicleReportCard(vehicle:scan:onOpen:)` with `scan: VINScanViewModel?`.

- [ ] **Step 1: Write the failing UI test** `testFoundVINLineOpensTheSheetWithCandidates` using fixture `vin-scan-ready`: open the first run, open the vehicle sheet, choose Find VIN in video, wait for `vehicle.scanCandidate`, close the sheet with the existing done button, assert `report.vinSearchStatus` exists with label `VIN found in video. Tap to review.`, tap it, assert `vehicle.scanCandidate` exists again (two rows), then `capture("auto-vin-found")`. Run `-only-testing:MechViewUITests/<class>/testFoundVINLineOpensTheSheetWithCandidates`: Expected: FAIL.
- [ ] **Step 2: Implement** the line in `VehicleReportCard`, below `summary`, shown only when `vehicle.savedVIN == nil` and `scan?.cardLine != nil`: for `.searching`, an `HStack` with `ProgressView()` and the text (`.font(.footnote)`, `.foregroundStyle(.secondary)`, `.fixedSize(horizontal: false, vertical: true)`); for `.found`, a `Button(action: onOpen)` with `Label(foundLineText, systemImage: "barcode.viewfinder")`, `minHeight: 44`. Both carry `.accessibilityIdentifier("report.vinSearchStatus")`; the searching spinner is `.accessibilityHidden(true)` and the text is the element. `ReportView.vehicleCard` passes `scan: scanSource?.scan`.
- [ ] **Step 3: Run** the UI test: Expected: PASS. Then run the whole UI group once (`-only-testing:MechViewUITests`, 1 worker): Expected: all pass, and say how many.
- [ ] **Step 4: Docs**: tick "Automatic VIN search" in `docs/ROADMAP.md` (pending phone check); add to `docs/VALIDATION.md` a short checklist: finish a new run whose video shows the plate, open the report, expect the line to appear and turn into "VIN found in video. Tap to review."; reopen the same report from Home: no new search; a report with a saved VIN: no line.
- [ ] **Step 5: Commit** `git add -A MechView MechViewUITests docs && git reset -q MechView.xcodeproj/project.pbxproj && git commit -m "Vehicle card: automatic VIN search line"`.
