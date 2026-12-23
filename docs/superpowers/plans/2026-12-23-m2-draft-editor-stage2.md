# Draft Editor Stage 2 (square and frame) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans (native) or superpowers:subagent-driven-development.

**Goal:** The mechanic can move, resize, add or remove a finding's square and pick a clearer frame within 5 s.

**Architecture:** Two more optional fields on `FindingOverride`; `ReportEdits.merge` applies them. A full-screen adjuster changes the edit sheet's draft; the sheet's Save writes it, so there is one write path. Touch maths is pure code in `MechViewKit`.

**Tech Stack:** Swift 6, SwiftUI, AVFoundation, Swift Testing, XCTest.

**Spec:** `docs/superpowers/specs/2026-12-22-m2-draft-editor-design.md`

## Global Constraints
- Never write `pass1.json`, `report.json`, `frames/` or `annotated/`. New pictures go under `r<N>/edits/`, fresh name per content; `edits.json` is written last.
- No Gemini or network use. Stored positions are integers 0...1000, `[ymin, xmin, ymax, xmax]`.
- A square the mechanic set is drawn exactly (no padding); the AI's squares keep `ArrowGeometry.outlineRect`.
- Reading the on-screen size of the fitted photo is allowed in the adjuster only.
- Frame strip: 0.25 s steps, up to 5 s either side of the finding's original time, thumbnails only.
- Frame tolerance zero, `appliesPreferredTrackTransform = true`.
- Unreadable `edits.json` never falls back to the AI's report. No third-party packages.

## Review Focus
1. Saving text or colour after adjusting the picture keeps the adjusted square and frame.
2. Opening the adjuster and pressing Done without touching anything changes nothing.
3. A square dragged past an edge or shrunk to nothing stays inside the photo and grabbable.
4. Original video missing or unreadable: no frame strip, square still editable.
5. A finding with no photo offers no adjuster.

---

### Task 1: Model, merge and file names (MechViewKit)
**Files:** Modify `Models/FindingOverride.swift`, `Models/ReportEdits.swift`, `Models/RunState.swift`; Test `Tests/MechViewKitTests/ReportEditsTests.swift`.
**Produces:**
- `FindingOverride.squareBox: [Int]?` (nil unchanged, `[]` removed, 4 values set) and `frameTimestamp: Double?`; both count in `isEmpty`.
- `MergedFinding.isExactBox: Bool`; merged `entry.box2d`, `entry.usedTimestamp`, `entry.hasArrow` reflect the edit.
- `RunFile.editedFrame(Int, String, Int)` (milliseconds) = `r<N>/edits/frames/<id>-<ms>.jpg`.
- `RunFile.editedAnnotated(Int, String, Severity, [Int], Int?, Bool)`: time and exactness are part of the name.

- [ ] Tests: `aSetSquareReplacesTheBoxAndIsExact`; `anEmptySquareRemovesBoxAndArrow`; `aNewFrameChangesOnlyTheTimestamp` (box kept, not exact); `oldEditsFilesStillDecode`; `aSquareThatIsNotFourValuesInRangeIsIgnored`.
- [ ] Watch fail (`swift test --package-path MechViewKit`), implement, pass, commit.

### Task 2: Draw exactly what was set
**Files:** Modify `Pipeline/PipelineProtocols.swift`, `MechView/Media/AnnotatedImageRenderer.swift`, `MechView/Screens/PhotoViewerModel.swift`, `RunViewModels.swift` (`ReportCard.isExactBox`); Test `MechViewTests/AnnotatedImageRendererTests.swift`, `PhotoViewerModelTests`.
**Produces:** `Annotating.annotate(frameJPEG:box:severity:exact:)`; a protocol extension keeps the 3-argument call (`exact: false`).

- [ ] Tests: `anExactSquareIsNotPadded` (pixels just outside the box are outline, the padded position is untouched); `theViewerPassesExactnessToTheRedraw`.
- [ ] Watch fail, implement, pass, commit.

### Task 3: Square touch maths (MechViewKit)
**Files:** Create `Geometry/SquareGeometry.swift`, `Tests/MechViewKitTests/SquareGeometryTests.swift`.
**Produces:**
- `enum SquareHandle { case move, topLeft, topRight, bottomLeft, bottomRight }`
- `SquareGeometry.handle(at: CGPoint, square: CGRect, reach: CGFloat) -> SquareHandle?` (view points; corners win over move; nearest corner when small)
- `SquareGeometry.dragged(_ box: [Int], _ handle: SquareHandle, dx: Int, dy: Int) -> [Int]` (inside 0...1000, each side >= 40)
- `SquareGeometry.normalized(_ translation: CGSize, fitted: CGSize) -> (dx: Int, dy: Int)`
- `SquareGeometry.newSquare: [Int]` = `[375, 375, 625, 625]`

- [ ] Tests: corner/move/miss hits; a tiny square still has four reachable corners; move stops at each edge without resizing; resize stops at minimum side and at the edge; zero fitted size gives no movement.
- [ ] Watch fail, implement, pass, commit.

### Task 4: Save path
**Files:** Modify `RunViewModels.swift`, `EditFindingViewModel.swift`; Test `MechViewTests/DraftEditorTests.swift`.
**Consumes:** Tasks 1-2.
**Produces:** `EditFindingViewModel.squareBox`, `.frame: (timestamp: Double, jpeg: Data)?`; `ReportViewModel.saveFields(_:frameJPEG:)` writes the frame first, redraws when colour, square or frame differ from the AI's, then `edits.json`.

- [ ] Tests: `savingTextKeepsTheSquareAndFrame`; `aNewFrameIsStoredAndUsedForBothPictures`; `removingTheSquareShowsThePlainFrame`; `aFailedFrameWriteLeavesTheReportUnchanged`; `resetBringsBackTheAIPicture`; `theAIsFilesAreUntouched`.
- [ ] Watch fail, implement, pass, commit.

### Task 5: Adjuster model and frames
**Files:** Create `MechView/Screens/SquareAdjusterModel.swift`; Modify `MechView/Media/FrameExtractor.swift`, app wiring where `ReportViewModel` is built; Test `MechViewTests/SquareAdjusterTests.swift`.
**Produces:** `protocol FrameStripReading { func thumbnail(original: URL, atSeconds: Double) async throws -> Data; func frame(original: URL, atSeconds: Double) async throws -> Data }` (long edge 200 / 1600); `SquareAdjusterModel` with `box: [Int]?`, `times: [Double]`, `selectedTime`, `addSquare()`, `removeSquare()`, `select(_:)`, `result() async throws`.

- [ ] Tests: `stripCoversFiveSecondsEachSideClampedToTheVideo`; `opensOnTheSquareAsDrawn` (AI box padded); `doneWithoutTouchingChangesNothing`; `noVideoMeansNoStrip`; `aSlowOlderFrameDoesNotReplaceANewerPick`.
- [ ] Watch fail, implement, pass, commit.

### Task 6: Adjuster screen
**Files:** Create `MechView/Screens/SquareAdjusterView.swift`; Modify `EditFindingView.swift`, `UITestFixtures.swift`, `MechViewUITests/UITests.swift`, `docs/ROADMAP.md`, `docs/VALIDATION.md`.
**Consumes:** Tasks 3-5.
**Screen:** Full screen on black: photo inset from the edges with the square and four corner handles (44 pt reach), one `DragGesture` in a named coordinate space, frame strip below, "Remove square" / "Add square", Cancel and Done. Opened by a "Move square or change frame" button under the sheet's thumbnail (`edit.adjust`); shown only when the finding has a photo. The thumbnail previews the result.

- [ ] UI test `testAdjustingTheSquareAndSaving`: open the sheet, adjust, drag the square, Done, Save enabled, save, card shows "Edited".
- [ ] Watch fail, implement, pass; run all UI tests and the editor, viewer and renderer suites; screenshot the adjuster; commit.
