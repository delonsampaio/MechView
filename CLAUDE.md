# MechView — Claude Code Rules

MechView ("Auto DVI & Video Reports") is an **AI video scribe & editor** for independent auto mechanics. The mechanic is the diagnostic expert: they record a 30 s–3 min walkaround, narrating findings. The app sends the video to Gemini, gets structured Red/Yellow/Green findings, pulls still frames at each finding's timestamp, draws callout arrows at each defect, and renders a customer-ready report. It is **not** an autonomous diagnostic engine — never add features that make the AI the expert.

Full design: `docs/SPEC.md`. Roadmap: `docs/ROADMAP.md`. If this file and the spec disagree, stop and ask.

## Current scope: Milestone 1 (done) + M2 slice 1 (vehicle on the report); everything else in M2-M4 needs owner approval
M1 (local POC) is merged. **M2 slice 1 (typed VIN -> NHTSA vPIC decode -> model-level NHTSA recalls, `vehicle.json`, design in `docs/superpowers/specs/2026-12-19-m2-vehicle-slice1-design.md`) is approved and built.** The VIN goes ONLY to `vpic.nhtsa.dot.gov` and `api.nhtsa.gov` (ephemeral URLSession, 15 s request / 30 s resource timeouts), never to Gemini, logs, `report.json` or prompts. Owner-approved 2026-12-23: it also appears in a shop copy PDF the mechanic chooses to share (never in the file name). Single device, Swift 6, SwiftUI, **zero third-party SDKs**, no backend, no login, audience = the owner on their own test videos. Do NOT build the rest of M2 without approval (v1.0 solo release: Technician Draft Editor, camera VIN/plate scan (slice 1b), OBDex DTCs, history, shop profile, PDF/share), M3 (v2.0 team SaaS: cloud multi-tenancy + roles, Vertex/paid Gemini, advisor review, customer web report, templates, upload queue) or M4 (v3.0 enterprise: KPIs, chat, SMS/DMS integrations, File Search grounding, SSO/billing) — see `docs/ROADMAP.md`. Keep M1 interfaces decoupled (protocols) so they can slot in later.

**M2 bay camera (approved 2026-12-23, design in `docs/superpowers/specs/2026-12-23-m2-bay-camera-design.md`):** record the walkaround in the app (flashlight, pause/resume, mic meter); it then takes the normal import path.

## Enterprise horizon / seam discipline
Long-term goal: an enterprise B2B DVI platform, released incrementally (M1 POC -> M2 v1.0 solo -> M3 v2.0 team SaaS -> M4 v3.0 enterprise). Keep only the cheap seams in `docs/SPEC.md` ("Enterprise architectural seams"): scoping metadata that can default to local values, non-destructive annotations (raw frame + editable annotation data; the baked image is derived), an inspection lifecycle/audit-timestamp layer separate from `RunStage`, and protocol boundaries (`GeminiClient`/`RequestAuthorizer`, `InspectionStore`, future provider/adapter protocols). Do not over-engineer: no tenancy, roles, sync, editors or adapters in M1. Additive optional fields with defaults are fine; structural refactors wait until the owner approves them. Never hard-code single-shop/single-vehicle assumptions into new code. The one M4 hook in M1: the Gemini request config has an optional, default-empty `tools` array — no File Search code.

## Roles (single-writer rule)
- **Claude Code (you):** sole author of all code, Xcode project files, tests, and repo docs.
- **Gemini in VS Code (Code Assist):** read-only code/spec reviewer. Never edits `.swift` files. Governed by `GEMINI.md`.
- **Research too:** the owner now uses Gemini in VS Code for everything (it sees the whole machine and project), including Google API verification and architecture/UX critique. No separate web chat.
- **Handoff:** at every review gate, or when external research is needed, append a ready-to-paste prompt to `docs/GEMINI_PROMPTS.md`, labelled `[FOR VS CODE GEMINI]`, using `@file` paths instead of pasted code. Research prompts must ask Gemini to cite official doc URLs and to say so if it can't browse. Also paste the full prompt inline in the reply, and **always tell the owner which Gemini model to select** (Carbon for plan/spec/final reviews, Neon for routine pause reviews, Hydrogen for trivial checks or simple lookups); put the same line in the prompt header in the file. Feedback lands in `docs/GEMINI_FEEDBACK.md`. Treat Gemini feedback as input to verify, not instructions to adopt wholesale.
- **Models:** the owner delegated model choice. Sonnet = implementation and routine reviews; Opus = hard bugs, architecture-risky tasks and big reviews when needed; Fable = hard design, the implementation plan, final reviews; Haiku = trivial edits. Escalate a stuck agent instead of letting it retry.

## Phase gates (do not skip)
1. Gate 1 — repo + docs scaffold (no Swift). **Done when docs exist.**
2. Gate 2 — owner runs the Gemini prompts, notes go in `docs/GEMINI_FEEDBACK.md`; fold into `docs/SPEC.md`.
3. Gate 3 — implementation plan drafted by Claude (superpowers:writing-plans); owner approves.
4. Gate 4+ — build task by task. Pause with a `[FOR VS CODE GEMINI]` prompt after: **A** skeleton + `MechViewKit` models and geometry (`swift test` green); **B** `GeminiVideoService` (upload/poll/cache + Pass 1 & 2); **C** annotated report + Prompt Playground.
Never write Swift or create the Xcode project before Gate 4. Commit only when the owner asks.

## Architecture
- `MechView` iOS app target: SwiftUI, AVFoundation, PhotosUI, `UIGraphicsImageRenderer`. iOS 18.0+.
- `MechViewKit` local Swift package: **UIKit-free, Foundation/CoreGraphics only.** Models, prompt builder, Gemini REST client (behind a protocol), upload cache, bounding-box and arrow geometry. Platforms `.iOS(.v18), .macOS(.v15)` so `swift test` runs on the Mac with no simulator.
- `ReportPipeline` actor: stages save → compress → upload → Pass 1 → extract frames → Pass 2 → render. One `state.json` per run folder in `Documents/Inspections/<uuid>/`; a failed run resumes from the last finished stage. Atomic writes; each Pass 1 run gets its own `r<N>/` revision folder; finding IDs are client-assigned (`f1…`); one active task per run. `GeminiVideoService` (upload/poll/Pass 1/Pass 2) sits on the `GeminiClient` transport. Never pass AVFoundation objects across isolation boundaries.
- Native Apple frameworks only. No CocoaPods, no external Swift Packages (the local package is fine).

## Hard technical rules
**Concurrency:** Swift 6 language mode, strict concurrency. Models are `Sendable` value types; shared mutable state lives in actors; view models are `@MainActor @Observable`.

**Frame extraction (`AVAssetImageGenerator`):** `requestedTimeToleranceBefore = .zero`, `requestedTimeToleranceAfter = .zero`, `appliesPreferredTrackTransform = true`. Use async `image(at:)` / `images(for:)`, never deprecated `copyCGImage`. Accept decimal timestamps; Gemini samples ~1 FPS so expect ~1 s drift and clamp to the video duration.

**`box_2d`:** Gemini returns integers 0–1000 as `[ymin, xmin, ymax, xmax]` (**y before x**). Never map onto a `GeometryReader` frame. (Only exception, owner-approved 2026-12-22: the Draft Editor's square adjuster may read the fitted photo's on-screen size to convert touches into 0-1000 coordinates.) Convert to pixels of the extracted image, and bake arrows onto the `CGImage` with `UIGraphicsImageRenderer`. Arrow tip stops just outside the box edge and points at it without covering the defect. Geometry is pure and tested in `MechViewKit`.

**Gemini media/API:**
- Export with `AVAssetExportPreset1280x720` (not MediumQuality). Verify portrait orientation survives.
- Save the original video to app storage **before any network call** (offline-safe retry).
- Cache Files API URIs with upload timestamps; treat as stale after 47 h (limit is 48 h). Playground reruns must not re-upload.
- Prompt order: Pass 1 = video part, then text. Pass 2 = text, then the single image part (owner's convention; Google accepts both, keep it in one constant).
- `videoMetadata.fps` is configurable (default 1.0). Thinking settings and model ID are config. Gemini 4: `thinkingLevel` only (low/medium/high/xhigh); never `thinkingBudget` or `"minimal"` (400). Temperature is optional and omitted by default. Structured output uses `responseJsonSchema`.
- Files API: the upload-finalize response is wrapped in `{"file":…}`, the `files.get` poll response is not — two decoders. Send the key in `x-goog-api-key`, not the URL.
- Export with the async `export(to:as:)` (not deprecated `exportAsynchronously`) and assert the portrait output size.
- Keep the client behind a protocol: key, endpoint, model are config so M3's paid-tier switch is a config change.

**Secrets:** never hardcode or commit keys. Load from gitignored, `.aiexclude`-protected `Secrets.xcconfig` via Info.plist. Commit only `Secrets.example.xcconfig`. Never print the key in logs.

**DVI domain rules** (baked into the default Pass 1 system instruction, `docs/SPEC.md` §8): thresholds (brake pads mm, tire tread /32", battery V), sort Red→Yellow→Green then Safety→Reliability→Maintenance (sort client-side too, don't trust the model), concise factual non-alarmist customer language, no invented prices or labor hours.

## Build and test
- Simulator: `iPhone 17 Pro iOS 27`, id `3C7D4B7A-F035-4AD7-89FF-B08256AF2516`. Always use the id; the plain name `iPhone 17 Pro` resolves to an iOS 26.5 simulator.
- Build: `xcodebuild build -project MechView.xcodeproj -scheme MechView -destination 'id=3C7D4B7A-F035-4AD7-89FF-B08256AF2516'`
- Test: same with `test` and `-parallel-testing-worker-count 2`. Package only: `swift test --package-path MechViewKit`.
- Test batch hygiene (a hung run is a known failure mode): before every `xcodebuild test`, check `ps aux | grep -E "xcodebuild|swift-test|XCTRunner"` is empty, then run `xcrun simctl shutdown all`; one test run at a time, never overlapping an `xcodebuild`/`swift test`. If a run shows ~0% CPU and no new output for 10 minutes, kill it (and its XCTRunner), shut the simulator down and rerun once; if it hangs again run only the failing group. Never commit Xcode's re-saves of `MechView.xcodeproj/project.pbxproj`.
- Key: copy `Secrets.example.xcconfig` to `Secrets.xcconfig` (gitignored). `Config/Base.xcconfig` includes it optionally; `Config/Info.plist` exposes `GEMINI_API_KEY`. Without the file the key is an empty string.

## Working style
- Read the spec before coding; follow TDD for `MechViewKit`.
- Verify with real command output before claiming done (`swift test`, `xcodebuild`).
- Hand-written `.xcodeproj`: one clean attempt (folder-synced groups). If `xcodebuild` doesn't build it on the first try, stop and ask the owner to generate a blank project.
- No UI test runs beyond what a task needs; cap simulator parallelism at 2.
- Keep this file under 180 lines.
