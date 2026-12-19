# MechView — Roadmap

Legend: [ ] todo · [x] done. Only Milestone 1 is in scope until the owner says otherwise.

## Process gates
- [x] Gate 1 — repo + docs scaffold (2026-12-18)
- [x] Gate 2 — Gemini research (Prompt 1) + VS Code spec review (Prompt 2) folded into `docs/SPEC.md` (2026-12-18)
- [x] Gate 3 — implementation plan approved (2026-12-18)
- [ ] Gate 4 — build (review pauses after Steps A, B, C)

## Milestone 1 — Local POC (current)
**Step A — skeleton + pure logic**
- [x] Hand-written folder-synced `MechView.xcodeproj` + `MechViewKit` package (iOS 18 / macOS 15), Swift 6 mode
- [x] Models: `Finding`, `Severity`, `Category`, `RunState`, `Pass2Result`
- [x] `NormalizedBox` → pixel rect (y before x), `ArrowGeometry`, `FindingSorter`
- [x] `swift test` green on macOS

**Step B — Gemini service**
- [x] `Secrets.xcconfig` loading + `Secrets.example.xcconfig`
- [x] `GeminiClient` protocol + REST implementation (upload, poll, generate), retry/backoff; request config model has an optional, default-empty `tools` hook (M4 seam; no File Search code)
- [x] `GeminiVideoService` + `UploadPolicy` (47 h staleness rule), `RequestAuthorizer`, raw response returned with every call
- [x] Pass 1 (video part, then text) and Pass 2 (text, then image) with validation
- [x] `ReportPipeline` actor: `state.json` resume, revision folders per Pass 1 run, atomic writes, upload record saved before polling, client-assigned finding IDs, one active task per run, `InspectionReport` wrapper
- [x] Video save-before-network, 1280x720 export, frame extraction with zero tolerance + preferred track transform

**Step C — report + playground**
- [x] Annotated frame rendering via `UIGraphicsImageRenderer`
- [x] Home / Processing / Report screens
- [x] Prompt Playground (hidden): edit instruction, model, fps, thinking, temperature; rerun on cached upload
- [x] Validation matrix, first pass: 5 AI-generated clips run on the owner's iPhone 2026-12-19, all pass criteria met (see `docs/VALIDATION.md`)
- [ ] Validation still open: real iPhone-recorded clips (incl. one over 2 minutes), fps 1.0 vs 2.0, timings and raw JSON from the container

## Milestone 2 — Data enrichment & export (NOT started)
Interfaces to keep decoupled in M1: `VehicleDataProvider`, `DTCLookup`, `ReportRenderer` → exporter.
- [ ] NHTSA vPIC VIN decode + Recalls API
- [ ] Bundled offline OBDex (CC0-1.0) DTC dictionary
- [ ] Exportable PDF / shareable customer report

## Milestone 3 — Commercialization (NOT started)
Interfaces to keep decoupled in M1: `GeminiClient` (config-only key/model swap), `InspectionStore`.
- [ ] Firebase Auth / Firestore / Storage multi-tenancy ("Shop Account"; Technician vs Manager roles)
- [ ] Migrate from AI Studio free tier to paid commercial Gemini API tier (data privacy / no training)

## Milestone 4 — Bulk Reference Grounding (post-M3, last priority; NOT started, do not design deeply)
Query bulk automotive reference data with Gemini's built-in File Search (`FileSearchStore` / `file_search` tool) or optional `google_search` grounding:
- [ ] NHTSA downloadable Manufacturer Communications / TSB flat files (`FLAT_TSBS.zip`)
- [ ] Custom shop-specific SOPs and checklists

**Only M1 implication:** the `MechViewKit` Gemini request configuration/payload model carries an optional `tools` hook (empty by default, encoded only when non-empty) so attaching a `file_search` store ID later is a config addition, not a client refactor. **No File Search or upload-store code in M1.**
