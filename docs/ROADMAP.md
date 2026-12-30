# MechView — Roadmap

Legend: [ ] todo · [x] done. Only Milestone 1 is in scope until the owner says otherwise.

**Product direction (owner, 2026-12-19):** MechView's long-term goal is a full enterprise B2B Digital Vehicle Inspection (DVI) platform for independent shops, multi-location auto groups and dealerships, with an AI-first video walkaround at its core. We release strictly incrementally: finish and validate the M1 local POC, ship a simple rock-solid v1.0 for solo and small mechanics (M2), then layer team SaaS (M3, v2.0) and enterprise scale (M4, v3.0) on top without rewrites. Later milestones are direction, not commitments: nothing from M2-M4 is built or designed in detail until the owner approves that milestone. See SPEC "Enterprise architectural seams" for the few cheap boundaries M1 keeps.

## Process gates
- [x] Gate 1 — repo + docs scaffold (2026-12-18)
- [x] Gate 2 — Gemini research (Prompt 1) + VS Code spec review (Prompt 2) folded into `docs/SPEC.md` (2026-12-18)
- [x] Gate 3 — implementation plan approved (2026-12-18)
- [x] Gate 4 — build (review pauses after Steps A, B, C; final whole-branch review done; merged to main 2026-12-19)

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

## Milestone 2 (v1.0) — Simple public release for solo mechanics and small bays (NOT started)
Interfaces to keep decoupled in M1: `VehicleDataProvider` / `VehicleEnrichmentProvider`, `DTCLookup`, `ReportRenderer` -> exporter, `InspectionStore`.
- [ ] Purpose-built bay camera UI: flashlight toggle, pause/resume, live mic audio meter for noisy bays (built on `m2-bay-camera`; iPhone check open)
- [x] Draft Editor stage 1 (branch `m2-draft-editor`): edit part name, summary, severity and measured value; remove, restore, reset (design `docs/superpowers/specs/2026-12-22-m2-draft-editor-design.md`; phone check pending)
- [ ] Draft Editor stage 2: move/resize/add/remove the square, pick a still within 5 s
- [ ] Technician Draft Editor, rest: edit AI summaries, override Red/Yellow/Green severity, scrub ±2 s to pick a sharper still frame, manually drag/adjust arrows or add callouts, mute/trim the clip
- [x] Typed-VIN entry -> NHTSA vPIC decode + model-level NHTSA recalls on the report (slice 1, branch `m2-vehicle`, design in `docs/superpowers/specs/2026-12-19-m2-vehicle-slice1-design.md`)
- [x] VIN from a photo or the walkaround video (slice 1b, branch `m2-vin-capture`: on-device Apple Vision, ranked check-digit-validated candidates, "Scan VIN" menu; phone checks: photo, barcode and video VIN read OK 2026-12-20; glare, Live Photo library, camera permission and Dark Mode also OK, see `docs/VALIDATION.md`)
- [ ] Live camera VIN scanner (VisionKit DataScanner, optional) and license plates (no free lookup source)
- [x] Automatic VIN search (merged to main; first phone try found the trigger never fired, fixed on branch `m2-auto-vin-fix`; phone retest pending). Owner-approved follow-up on the same branch: one clean VIN found in the video is filled in and looked up by itself; reads that need checking get a "needs checking" line: after a report finishes, search the original video for a VIN in the background and show a "VIN found in video, tap to review" prompt (same confirm step; never auto-fills). The manual "Find VIN in video" stays, since it is still useful after the fact. Owner approved doing this after the phone tests of slice 1b.
- [x] Report photo viewer (branch `m2-photo-viewer`): tap a finding photo for full screen with pinch/double-tap zoom and pan, arrow on/off, swipe between findings, full-size re-read of the same moment from the original video. Phone check pending (`docs/VALIDATION.md`). Design: `docs/superpowers/specs/2026-12-22-m2-photo-viewer-design.md`
- [ ] Offline bundled `OBDex` (CC0-1.0) DTC lookup dictionary
- [ ] Local vehicle inspection history, including previously declined/recommended work
- [ ] Basic shop profile (shop name, logo, phone) + polished PDF and native share-sheet export (shop copy PDF built on `m2-pdf-share`; logo, phone and a customer copy still open)

Backlog (owner, 2026-12-30; needs design approval):
- [ ] Recommended services the technician says aloud (oil change, brake flush and the like) listed in their own "Services" section of the report and PDF, with no photo or arrow needed; never suggested by the app from mileage or on its own (research: `docs/research/2026-12-30-services-research.md`)
- [ ] Part lookup by VIN (OEM and aftermarket) for repairs the technician calls out, confirmed by a person before ordering; part numbers only from a real parts catalog, never from the AI (research: `docs/research/2026-12-30-part-lookup-research.md`)

Before a first real shop tries it (research 2026-12-23):
- [ ] Gemini key on the paid tier, so customer videos are not used for training
- [ ] Delete a report (and its uploaded video)
- [ ] The shop's consent to record audio in the bay

Later, after the proof of concept (research 2026-12-23):
- [ ] Repair order picked from a list of jobs sent to the app (needs logins, a server and a link to the shop's software)
- [ ] Odometer from a photo of the dashboard, with miles/km, confirmed by the mechanic
- [ ] Shop name, logo and phone on a settings screen
- [ ] Technician picker for shared phones, then logins
- [ ] A customer copy of the PDF (a shop copy exists)

Before a public App Store release:
- [ ] Gemini key moved to a server (it is in the app today)
- [ ] Permission asked before video goes to third-party AI (guideline 5.1.2(i))
- [ ] Privacy policy, App Privacy labels, `PrivacyInfo.xcprivacy`
- [ ] Prompt Playground hidden in Release builds

## Milestone 3 (v2.0) — Connected shop team SaaS (NOT started)
Interfaces to keep decoupled in M1: `GeminiClient` (config-only key/model swap), `RequestAuthorizer`, `InspectionStore`.
- [ ] Cloud backend with strict multi-tenancy (`Organization -> Location -> Users`) and role-based access control (`Org Admin`, `Location Manager`, `Service Advisor`, `Technician`)
- [ ] Commercial, privacy-safe Gemini API / Vertex AI migration (zero model training, DPA, optional plate/VIN retention policies)
- [ ] Service Advisor Review Gate: review the tech draft, refine wording, map findings to canned jobs/estimates before release
- [ ] Interactive customer web report: branded mobile link via SMS/email, per-item Approve/Decline, digital signature, "Customer Viewed" alerts, declined-job follow-up history
- [ ] Configurable multi-point inspection templates (including required photos and Green "passed" checklist items)
- [ ] Bay-resilient background upload queue: text/stills before heavy video, auto-resume on dropped shop Wi-Fi

## Milestone 4 (v3.0) — Enterprise and multi-location scale (NOT started; do not design deeply)
- [ ] Cross-location template standardization and executive KPI analytics dashboard (ARO, approval rate, tech completion, time-to-approval per location)
- [ ] Two-way customer SMS and internal tech-to-advisor bay chat
- [ ] Shop Management System (SMS/DMS) integrations (Tekmetric, Shopmonkey, Mitchell 1 Manager SE, Shop-Ware) + webhooks/public API
- [ ] Bulk automotive reference grounding using Gemini File Search (`FileSearchStore` / `file_search` tool) for NHTSA Manufacturer Communications/TSB flat files (`FLAT_TSBS.zip`) and corporate shop SOPs/manuals
- [ ] Enterprise security and billing: audit logs, SSO/SAML, white-label custom domains, B2B multi-seat web billing

**Only M1 implication of M4:** the `MechViewKit` Gemini request configuration carries an optional `tools` hook (empty by default, encoded only when non-empty) so attaching a `file_search` store ID later is a config addition, not a client refactor. **No File Search or upload-store code in M1.**
