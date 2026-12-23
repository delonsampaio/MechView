# Draft Editor, Stage 1 (text, colour, measured value, remove) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The mechanic can correct, remove, restore and reset findings on a report without changing the AI's answer.

**Architecture:** An overlay file `r<N>/edits.json` merged over `report.json` by one pure function in `MechViewKit`. Redrawn images are a derived cache whose name encodes colour and box.

**Tech Stack:** Swift 6, SwiftUI, `MechViewKit`, Swift Testing, XCTest UI tests.

**Spec:** `docs/superpowers/specs/2026-12-22-m2-draft-editor-design.md` (stage 2, the square and frame picker, gets its own plan).

## Global Constraints
- Never write `pass1.json`, `report.json`, `frames/`, `annotated/` from editing code.
- No Gemini call and no network use.
- Edits belong to one revision.
- Unreadable `edits.json` or run state: show an error, never the AI's text, never overwrite the file.
- No new dependencies. Never commit `project.pbxproj` re-saves.

## Review Focus
- Retry of a partly failed run after edits: edits, counts and colours stay; a newly found arrow appears in the edited colour.
- Removing every finding: report shows the Removed list, not "No findings were recorded".
- Editing back to the original values: the override disappears and "Edited" goes away.
- Blank part name or summary: Save disabled.
- Disk write failure on Save: sheet stays open, old version intact.

---

### Task 1: Edits model, merge and storage (`MechViewKit`)

**Files:** Modify `Models/FindingOverride.swift`, `Models/RunState.swift` (RunFile); create `Models/ReportEdits.swift`; test `Tests/MechViewKitTests/ReportEditsTests.swift`.

**Interfaces (produces):**
- `FindingOverride` gains `removed: Bool?`, `measuredValue: String?` (nil = unchanged, "" = cleared); `var isEmpty: Bool`.
- `static func FindingOverride.make(original: Finding, component: String, severity: Severity, customerSummary: String, measuredValue: String) -> FindingOverride` (fields equal to the original, after trimming, stay nil).
- `struct ReportEdits: Codable, Sendable, Equatable { schemaVersion = 1; updatedAt: Date; overrides: [FindingOverride]; subscript(findingID:) -> FindingOverride?; mutating func set(_ o: FindingOverride) }` (`set` drops the entry when `o.isEmpty`).
- `struct MergedFinding { entry: ReportFinding; isEdited: Bool }`; `struct MergedReport { findings: [MergedFinding]; removed: [MergedFinding] }` with `count`, `worstSeverity`.
- `static func ReportEdits.merge(_ report: InspectionReport, with edits: ReportEdits) -> MergedReport`, ordered by `FindingSorter.sorted`.
- `RunFile.edits(Int)` -> `r<N>/edits.json`; `RunFile.editedAnnotated(Int, String, Severity, [Int])` -> `r<N>/edits/annotated/<id>-<severity>-<box joined by ->.jpg`.
- `extension InspectionStore { func edits(revision: Int, run: UUID) async throws -> ReportEdits?; func saveEdits(_:revision:run:) async throws }` (nil when missing; throws when unreadable or not decodable).

- [ ] Write failing tests: override diffing (equal, whitespace only, cleared measure), set/drop, merge (recolour moves order, removed split out, unknown id ignored, counts, worst), codable round trip, missing vs corrupt file, `removeDerivedFiles` leaves `edits.json`.
- [ ] Run `swift test --package-path MechViewKit`; expect compile failures.
- [ ] Implement; rerun; expect all pass. Commit.

### Task 2: Retry keeps the edited summary

**Files:** Modify `Pipeline/ReportPipeline.swift` (`render`); test in the pipeline tests.

- [ ] Failing test: a run with an override recolouring the only red finding to green, then a Pass 2 retry, ends with `worstSeverity == .green`; with a removal, `findingCount` is one lower.
- [ ] `render` sets `findingCount`/`worstSeverity` from `merge`; if `edits` throws, leaves both unchanged.
- [ ] `swift test` green. Commit.

### Task 3: Report screen reads the merged report

**Files:** Modify `MechView/Screens/RunViewModels.swift`; test `MechViewTests/ViewModelTests.swift`.

**Interfaces:** `ReportViewModel(… annotator: any Annotating = AnnotatedImageRenderer())`; `ReportCard.isEdited: Bool`; `ReportViewModel.removed: [ReportCard]`; `func reload() async` (no `.loading` flash); `private(set) var revision: Int`; `var originals: [String: Finding]`.

- [ ] Failing tests: overrides shown and re-sorted; removed cards absent from `sections` and `counts`, present in `removed`; `isEmpty` false when all removed; corrupt `edits.json` and unreadable state give `.failed`; recoloured finding with a box uses the `editedAnnotated` file (rendered on load if missing, e.g. after a retry found the box).
- [ ] Implement: state read must succeed (no `try?`); merge; when severity differs and there is a box and a raw frame, ensure the derived file and use it for `imageURL`/`annotatedURL`.
- [ ] Run the view model tests; expect pass. Commit.

### Task 4: Editor view model

**Files:** Create `MechView/Screens/EditFindingViewModel.swift`; test `MechViewTests/EditFindingViewModelTests.swift`.

**Interfaces:** `@MainActor @Observable final class EditFindingViewModel: Identifiable` with `component`, `severity`, `summary`, `measuredValue`, `isDirty`, `canSave`, `isEdited`, `errorMessage`; `func save() async -> Bool`, `remove() async -> Bool`, `resetToOriginal() async -> Bool`. `ReportViewModel.makeEditor(for id: String) -> EditFindingViewModel?`, `func restore(_ id: String) async`.

- [ ] Failing tests: save writes only `edits.json` (report.json and pass1.json bytes unchanged); redrawn image written before `edits.json`; `RunState` count and worst follow; blank fields block save; failed write returns false, keeps old file and sets a message; remove/restore/reset; restore keeps text overrides.
- [ ] Implement with read-modify-write of the current revision's edits. Run; pass. Commit.

### Task 5: Editor screen, removed list, rerun warning

**Files:** Create `MechView/Screens/EditFindingView.swift`; modify `ReportView.swift`, `PlaygroundView.swift`, `PlaygroundViewModel` file, `App/AppEnvironment.swift` if wiring needs it, `MechViewUITests/UITests.swift`, `docs/ROADMAP.md`, `docs/VALIDATION.md`, `docs/SPEC.md` §15.

**Identifiers:** `report.edit`, `report.edited`, `report.removed`, `report.restore`, `edit.component`, `edit.severity`, `edit.summary`, `edit.measured`, `edit.save`, `edit.cancel`, `edit.remove`, `edit.reset`.

- [ ] Failing UI test on `report-mixed`: edit summary and colour, Save, see new text and "Edited"; remove, open "Removed (1)", restore.
- [ ] Failing test: Playground model reports `hasEdits` for an edited revision.
- [ ] Implement: card Edit button; `.sheet(item:)` with `.interactiveDismissDisabled(isDirty)`; confirm before Reset; "Removed (n)" disclosure; "Edited" mark; confirm before rerun when `hasEdits`. `onDisappear`/`.task` behaviour of the report must not change.
- [ ] Run package tests, unit tests and all UI tests; screenshot the sheet. Commit.
