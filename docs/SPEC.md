# MechView — Specification (Milestone 1)

Status: Gate 2 in progress, 2026-12-18. Owner-approved approach (Layout B). Gemini Prompt 1 research folded in (raw answer in `docs/GEMINI_FEEDBACK.md`); Prompt 2 spec review still pending. Items Claude could not confirm are marked **[UNVERIFIED]**.

## 1. Intent and why
Independent mechanics lose time and trust writing inspection reports. The mechanic already knows what is wrong; they can narrate it while walking around the car. MechView turns that narrated video into a customer-ready Red/Yellow/Green report with a still frame and a callout arrow per finding. **The mechanic is the diagnostic expert; the AI is a scribe and editor.**

## 2. Milestone 1 goal
A single-device proof of concept, used only by the owner on personal test videos, proving this loop works reliably:

raw iPhone walkaround video → accurate structured findings → accurate `box_2d` callout arrows → clean Red/Yellow/Green report.

### Goals
- Pick (PhotosPicker) or record a video; save it locally before any network call.
- Compress to 720p; two-pass Gemini flow; annotated images; readable report.
- Hidden developer **Prompt Playground** to edit the system instruction and re-run against a cached upload without recompiling.
- Clean native SwiftUI: readable R/Y/G cards, crisp arrows.

### Non-goals (M1)
No PDF/SMS/share flows, shop branding, accounts, backend, VIN/plate redaction, privacy workflows, VIN decode, recalls, DTC dictionary, repair pricing, App Store polish, and no bulk reference grounding (TSB files, shop SOPs, File Search; that is Milestone 4, see `docs/ROADMAP.md`).

### Anti-goals (a failure even if it technically works)
- The AI invents findings, measurements, prices or labor hours the mechanic did not say.
- Arrows that point at the wrong thing or cover the defect.
- Rotated (90°) or letterbox-shifted frames/arrows.
- Losing a recording because the network failed.

## 3. Constraints
Swift 6 strict concurrency; SwiftUI; AVFoundation, PhotosUI, URLSession, UIGraphicsImageRenderer only; no third-party SDKs or external packages; iOS 18.0+; secrets only via gitignored `Secrets.xcconfig`; a Google AI Studio API key for M1 (behind a swappable config). The owner has Google Cloud credits (about $70 for testing plus a monthly amount, 2026-12-18), so the key may belong to a billing-linked project (paid-tier terms: no training on content, higher limits) or to a free-tier project. The app code is identical either way; the owner chooses which project the key comes from. Own test videos only in M1 regardless.

## 4. Approaches considered
| | Layout | Verdict |
|---|---|---|
| A | One app target | Rejected: logic tests need a simulator; soft boundaries. |
| **B** | **App target + local `MechViewKit` package** | **Chosen by owner.** Pure logic tested with `swift test` on macOS; precedent in ServerTwo's `PickleballKit`. |
| C | 4–5 packages | Rejected: ceremony for a POC. |

Xcode project: Claude hand-writes a minimal folder-synced `.xcodeproj` at Gate 4 (one attempt; on failure the owner generates a blank project).

## 5. Architecture
```
MechView/
  MechView/                 iOS app target (SwiftUI, AVFoundation, PhotosUI, UIGraphicsImageRenderer)
  MechViewKit/              local Swift package, UIKit-free
    Models/                 Finding, Severity, Category, RunState, Pass2Result
    Prompts/                PromptBuilder, DefaultSystemInstruction
    Gemini/                 GeminiClient protocol + REST impl, GeminiVideoService, UploadPolicy, CallLog
    Storage/                InspectionStore protocol + file impl, ImportPolicy
    Support/                SecretsLoader, Redactor
    Pipeline/               ReportPipeline actor (+ Compressing/FrameSource/Annotating protocols)
    Geometry/               NormalizedBox, PixelRect, ArrowGeometry
    Sorting/                FindingSorter
  MechViewTests/ , MechViewKit/Tests/
  docs/
```
`MechViewKit` platforms: `.iOS(.v18), .macOS(.v15)`. It may import Foundation and CoreGraphics (value types only); never UIKit/SwiftUI/AVFoundation.

### 5.1 Protocol seams (keep M2/M3 decoupled)
- `GeminiClient` — upload, poll, generate. Config: API key, base URL, model ID, thinking mode, and an optional `tools` array (default empty; omitted from the payload when empty). The `tools` hook exists only so Milestone 4 can attach a `file_search` store ID or `google_search` grounding as a config change. M1 writes no File Search, store-upload or grounding code, and the Playground does not expose it. Shape for later (camelCase): `{"fileSearch":{"fileSearchStoreNames":["fileSearchStores/<id>"]}}` or `{"googleSearch":{}}`; the two cannot be combined in one request.
  Auth is a small injectable `RequestAuthorizer` (M1: adds `x-goog-api-key`; M3 could add a Bearer token or point at a backend proxy). Every call returns the decoded value **and** the raw response JSON (the Playground needs it; M4 can read grounding metadata from it).
- `GeminiVideoService` — the Gemini-specific workflow built on `GeminiClient`: upload + poll + staleness check (`UploadPolicy`, pure 47 h rule), Pass 1, Pass 2. This is the "Step B" deliverable in `CLAUDE.md`.
- `InspectionStore` — owns every path under the run folder and all reads/writes (M1: file system; M3: could add Firestore/Storage). Writes are atomic (temp file + rename). The upload record lives in `state.json`; there is no separate upload cache store.
- All protocols are `Sendable`; AVFoundation objects (`AVAsset`, `AVAssetImageGenerator`, `AVAssetExportSession`) are never passed across isolation boundaries (pass `URL`s and `Sendable` config snapshots, create the AV objects inside the task that uses them). The pipeline publishes `Sendable` state snapshots to `@MainActor @Observable` view models; frame extraction and rendering run off the main actor. Playground settings are read into a `Sendable` `GeminiRunConfig` value before a run, never read from `UserDefaults` mid-run.
- `ReportRenderer` — findings + annotated images → view model (M2 adds PDF exporter on the same model).
- `VehicleDataProvider`, `DTCLookup` — declared in M2, not now.

### 5.2 `ReportPipeline` actor
Stages, each idempotent and resumable:
`saved → compressed (1280x720, §6.0) → uploading → uploaded → pass1Done → pass2Done → rendered` (frames are extracted lazily inside Pass 2 because of the `t±1 s` fallback; the JPEG actually sent is saved as `frames/<id>.jpg`) (or `failed(stage, message)`).

Run folder `Documents/Inspections/<uuid>/`:
```
original.<ext>        copied from PhotosPicker's temp file inside the picker callback (atomic copy,
                      original extension kept), before any network call
compressed.mp4        1280x720 export
state.json            single source of truth: schemaVersion, stage, upload {name, uri, uploadedAt, state},
                      current revision number, errors
r<N>/                 one folder per Pass 1 run ("revision")
  config.json         the full run config that produced this revision (model, fps, thinking, temperature, mediaResolution, Pass 2 concurrency, tools, and the whole system instruction text, not a hash)
  pass1.json          {"rawResponse": <model text>, "findings": [Finding, sorted, ids f1...], "dropped": [{"index", "reason"}]}
  report.json         the versioned InspectionReport for this revision
  frames/<id>.jpg     the JPEG sent to Pass 2 that the box belongs to
  pass2/<id>.json     {"usedTimestamp": <s>, "box_2d": [ymin,xmin,ymax,xmax] | null, "found": bool, "error": <text, only on failure>}
  annotated/<id>.jpg  frames/<id>.jpg with the arrow (unchanged when there is no box)
```
Rules:
- **Revisions:** a Playground "Re-run Pass 1" creates `r<N+1>/` and leaves older revisions intact (so results can be compared, and stale frames/IDs can't collide). Upload and originals are shared across revisions.
- **Atomic writes:** every file is written to a temp name and renamed, and `state.json` advances only after the file it points to exists.
- **Upload record first:** `state.json` records the Files API `name`/`uri` as soon as the upload finalizes (stage `uploading`), before `ACTIVE` polling, so a crash mid-poll resumes polling instead of re-uploading.
- **Resume:** continue from the last stage whose output exists and validates. An upload older than 47 h is expired and re-uploaded.
- **Finding IDs are assigned by the client** (`f1`, `f2`, … in timestamp order, after decoding). The model's own `id` is ignored, so file names are always safe and unique.
- **Failures:** any error sets `stage = failed`, `failedStage` to the stage being worked on (`compressed`, `uploading`, `pass1Done`, `pass2Done` or `rendered`) and a readable `failureMessage`; `start` never throws. A later `start` resumes at `failedStage`. Cancellation is not a failure: the run stays at its last finished stage. If some Pass 2 calls fail, the report is still written (those findings without an arrow) and the run is `failed` at `pass2Done`; retrying repeats only those findings.
- **Reentrancy:** the pipeline keeps at most one active task per run UUID; a second Retry or Playground action while one is running is ignored (or queued), so a run can never double-upload.
- **Duration check:** at import, reject clips under 1 s; warn (but allow) over 3 minutes. Product target is 30 s–3 min.
- **Report wrapper:** the rendered report is a versioned `InspectionReport` (`schemaVersion`, run metadata, findings), so M2 (VIN/recalls/PDF) extends the wrapper and never rewrites `pass1.json`.

## 6. Gemini flow
API details below were checked by Gemini against Google's docs (2026-12-18) and spot-checked by Claude; anything still unconfirmed is marked **[UNVERIFIED]**. Base URL `https://generativelanguage.googleapis.com`, version `v1beta`, key sent in the `x-goog-api-key` header (never in the URL, so it can't leak into logs). `generateContent` JSON is camelCase.

### 6.0 Compression
Export with `AVAssetExportPreset1280x720` using the async API `try await session.export(to:as: .mp4)` (`exportAsynchronously` is deprecated in iOS 18). Apple does not document that portrait clips come out upright, so after export the app **asserts the output's display size and `preferredTransform`**: a portrait source must end up displaying as 720×1280. If it doesn't, fall back to an `AVVideoComposition` with `renderSize` 720×1280 and the source transform applied. Validation-matrix clip 1 must also confirm Gemini describes upright frames. (Pass 2 frames come from the original, so this only affects Pass 1.)

### 6.1 Upload
Files API resumable upload of `compressed.mp4`:
1. `POST /upload/v1beta/files` with headers `X-Goog-Upload-Protocol: resumable`, `X-Goog-Upload-Command: start`, `X-Goog-Upload-Header-Content-Length: <bytes>`, `X-Goog-Upload-Header-Content-Type: video/mp4`, `Content-Type: application/json`; body `{"file":{"display_name":"inspection.mp4"}}`. Read the `X-Goog-Upload-URL` response header (case-insensitive).
2. `POST` the raw bytes to that URL with `X-Goog-Upload-Offset: 0`, `X-Goog-Upload-Command: upload, finalize`. The response is **wrapped**: `{"file":{name, uri, state, ...}}`.
3. Poll `GET /v1beta/{name}` until `state == ACTIVE` (abort on `FAILED`). **This response is NOT wrapped**: the file object is at the top level. Use two separate `Decodable` types, not one.

Store `uri` and `uploadedAt`. Files expire at 48 h (confirmed). Limits: 2 GB per file, 20 GB per project. Inline video only if the whole request is under 20 MB (don't; always use Files API so Playground reruns are free).

### 6.2 Pass 1 — video → findings
`generateContent` with `systemInstruction` (editable default, §8), `contents: [ {fileData(uri, mimeType), videoMetadata{fps}}, {text: pass-1 task prompt} ]` — **video part first, text after**. `responseMimeType: application/json` plus a response schema matching §7. `videoMetadata` is a sibling of `fileData` inside the same part: `{"fileData":{...},"videoMetadata":{"fps":1.0}}` (range `(0, 24]`, default 1.0).

Config (all editable in the Playground):
- **Model ID:** default `gemini-4-hydrogen`; fallback `gemini-3.5-flash-lite`. Free-tier availability of Hydrogen is **[UNVERIFIED]** (Gemini says yes; Claude found no official list). The Playground has a "List models" button (`GET /v1beta/models`) to see what the key can use.
- **Thinking:** a `ThinkingConfig` enum, never both fields, validated per model family. Gemini 4: `thinkingLevel` ∈ `low | medium | high | xhigh` (Gemini 4's own default is high; MechView's defaults are Pass 1 medium and Pass 2 low; **never** `minimal`, **never** `thinkingBudget`, either gives 400). Gemini 3.x: `minimal | low | medium | high` (no `xhigh`). Gemini 3.x: `thinkingLevel`. Gemini 2.5 (legacy, deprecated for new projects): `thinkingBudget`.
- **Temperature:** optional, **omitted by default**. Gemini reports Gemini 4 ignores it under reasoning; Claude could only confirm this for Gemini 4 Neon **[UNVERIFIED for Hydrogen]**. Do not rely on it for determinism.
- **`mediaResolution`:** optional, unset by default; encoded as `MEDIA_RESOLUTION_LOW|MEDIUM|HIGH`. (Video costs roughly 70 tokens/frame at LOW and 258–280 at default/HIGH, plus ~25–32 audio tokens/s.)
- **Structured output:** `responseMimeType: application/json` plus `responseJsonSchema` (current standard; standard JSON Schema, `["string","null"]` for nullable). Never send `responseSchema` in the same request. Agentic video understanding stays off (static mode only).
- **Timestamps:** Gemini's native format is `MM:SS`; sub-second values are not documented as reliable. M1 keeps `timestamp_seconds` and logs the drift on the validation clips. If drift is bad, switch the schema to `timestamp_mm_ss` and parse client-side.

### 6.3 Frame extraction (app target)
`AVAssetImageGenerator` on `original.<ext>` (full quality) with `requestedTimeToleranceBefore/After = .zero`, `appliesPreferredTrackTransform = true`, async `image(at:)`. Clamp the time to `[0, end − one frame]`, where `end` is the VIDEO track's own end (audio can outlast video on iPhone clips; a zero-tolerance request at or past the end fails), and retry once a few frames earlier if the last frame still cannot be read. Encode JPEG ~0.85, long edge ≤ 1600 px.

### 6.4 Pass 2 — frame → `box_2d`
One call per finding: `contents: [ {text: task prompt}, {inlineData: jpeg} ]` — **text first, then the single image**. The prompt gives `component` and `visual_target_hint` and asks for JSON (§7.2). Coordinates are normalized `0–1000`, `[ymin, xmin, ymax, xmax]`. Google's docs are inconsistent on single-image part order (some examples put the text first, general guidance says media first), and the API accepts both. The owner's convention (text first) stays as the default and lives in one `PromptBuilder` constant, so it can be flipped and compared on clip 1 if arrows look off.

Drift fallback (my proposal): if `found == false`, retry once with frames at `t+1 s`, then `t−1 s` (skip any timestamp that clamps to one already tried); if still not found, render the finding without an arrow (still show the frame). On resume/retry, findings whose `pass2/<id>.json` already exists are skipped.

Deferred idea (from the Prompt 2 review, build only if the validation clips show blurry frames): pick the sharpest of a few local candidates within ±0.5 s of `t` (Laplacian variance via CoreImage/vImage) before calling Pass 2. It costs no API calls, but "sharpest" is not always "the right moment", so it is not in the first build.

### 6.5 Calls per run
1 upload + 1 Pass 1 + N Pass 2 (N = findings, typically 3–12). Pass 2 concurrency is configurable (default 2, Playground setting). Google no longer publishes fixed free-tier numbers; the live RPM/TPM/RPD for the project are in AI Studio → Rate Limits, quotas are per project (not per key) and reset at midnight Pacific. Retry 429/5xx up to 3 times (4 attempts) with doubling delays from 1 s, honoring `Retry-After`. Generated text skips parts marked `thought: true`.

## 7. Schemas

### 7.1 Pass 1 output
```json
{
  "findings": [
    {
      "id": "string",
      "component": "Front Left Brake Pads",
      "severity": "red | yellow | green",
      "category": "safety | reliability | maintenance",
      "timestamp_seconds": 14.5,
      "measured_value": "2 mm",
      "dtc_codes": ["P0420"],
      "tech_transcript": "Front left pads are down to 2 mil, metal on metal soon.",
      "customer_summary": "Front left brake pads measure 2 mm (below the 3 mm safety threshold) and require immediate replacement to prevent rotor damage.",
      "visual_target_hint": "inner brake pad against the rotor caliper"
    }
  ]
}
```
Added 2026-12-23: a top-level `odometer` (`string | null`), the mileage only if the mechanic says it aloud. It is offered when sharing and never filled in by itself. Also `odometer_shown` (total odometer read off the dashboard, never a trip meter) and `odometer_timestamp_seconds`; the app shows the still from that moment and puts it in the shop PDF unless turned off.

Clarifications (Claude's calls): `measured_value` is `string | null` (null when no measurement was spoken); `dtc_codes` is `[]` when none; `id` from the model is ignored and replaced by a client-assigned `f1`, `f2`, … (§5.2); `timestamp_seconds` is a non-negative number. The decoder is lenient on extra keys and strict on enums; a bad finding is dropped with a logged error, not a whole-run failure.

### 7.2 Pass 2 output (Claude's design)
```json
{ "found": true, "box_2d": [ymin, xmin, ymax, xmax], "label": "string" }
```
`box_2d` is **nullable** in the schema (`"type": ["array","null"]`), `null` when `found == false`; a required array would force the model to invent coordinates. Google defines no built-in "not found" convention, so this is our own. Validation: four integers in `0…1000`, `ymin < ymax`, `xmin < xmax`; otherwise treat as `found == false`.

## 8. Default Pass 1 system instruction (editable in Playground)
Stored in `MechViewKit/Prompts/DefaultSystemInstruction.swift` and shown in the Playground with a "Reset to default" button.

> You are a scribe for an independent auto mechanic. The mechanic records a walkaround video, pointing at issues and narrating what they see and recommend. You do not diagnose. Report only items the mechanic narrates. Never add findings, measurements, DTC codes, repair prices or labor hours that the mechanic did not say aloud; do not report something you can only see in the video.
>
> For each distinct component or issue the mechanic discusses, output one finding in the required JSON schema. Include `id` (any short string), `measured_value` (exactly as spoken, e.g. "2 mm"; `null` if no measurement was spoken) and `dtc_codes` (only codes the mechanic spoke; `[]` if none). `timestamp_seconds` is the clearest moment when the mechanic is pointing at or showing the item, not merely naming it (decimal seconds from the start of the video). `tech_transcript` is the mechanic's words, lightly cleaned. `customer_summary` is one or two sentences of concise, factual, non-alarmist, customer-ready language: no shop slang, no scare language, no prices, no labor hours. When a measured value is spoken and the item is one of the three below, state the value and the threshold it was compared against; never quote any other threshold. `visual_target_hint` describes, in a few words, exactly what part of the frame a person should point at.
>
> Severity. Precedence: (1) an explicit judgment by the mechanic ("fine", "needs replacing now") wins, except that if it conflicts with a threshold below, use the MORE severe of the two; (2) otherwise apply the thresholds for the three listed items; (3) for any other item with no stated judgment, base severity on the mechanic's words (e.g. "needs replacing soon" is yellow) and never on your own knowledge. Convert units when needed (1/32" is about 0.8 mm; "mil" and "mils" mean millimetres for brake pads) but keep the spoken value in `measured_value`.
> - Brake pads (industry convention, owner decision 2026-12-18): green > 5 mm; yellow > 3 mm up to 5 mm (inclusive); red 3 mm or less. So "3 mil" is red.
> - Tire tread: green > 5/32"; yellow 3/32"–5/32" (inclusive); red < 3/32".
> - Battery voltage: green > 12.4 V; yellow 12.0–12.4 V (inclusive); red < 12.0 V. These apply ONLY to resting (engine-off) battery voltage. Do not apply them to a running/charging reading (about 13.5–14.7 V) or a cranking reading (about 9–11 V under load); use the mechanic's own judgment for those and do not invent a severity from the number.
> - Cosmetic versus body rust (owner decision 2026-12-19). These are defaults for when the mechanic gives no judgment of their own: an explicit judgment by the mechanic still wins (precedence rule 1), and the more-severe-of rule applies only to the three threshold items above, not to these. Rust on painted body panels (body panels only) is yellow, because it can lead to a leak or perforation if not dealt with; rust on brakes, brake lines, frame or subframe, suspension or exhaust is not covered here and follows the normal rules. Purely cosmetic items with no effect on function or integrity are green: light surface scratches, rust or wear on a badge, logo or emblem, road tar or glue. A scratch that, as the mechanic describes it, goes through the paint to bare metal or shows rust is yellow. This is an exception to the green-findings rule below: a cosmetic item the mechanic narrates (a little scratch, road tar, rust on a logo) is still reported, as green, even though they did not call it fine. Category stays `maintenance` for these items.
> - Anything unsafe to drive (e.g. metal-on-metal braking, leaking brake fluid, cracked tire sidewall) is red even without a number.
>
> Category: `safety` (brakes, tires, steering, suspension, lights, anything affecting control or visibility), `reliability` (battery, belts, hoses, fluids that risk breakdown), `maintenance` (routine service items, wear within limits).
>
> Sort findings red, then yellow, then green; within each severity sort safety, then reliability, then maintenance. Include green findings only when the mechanic explicitly says an item is good or fine, speaks a measurement for brake pads, tire tread or resting (engine-off) battery voltage that lands in the green range, or narrates a cosmetic item (the exception above). If the video contains no inspection findings, return `{"findings": []}`.

The client sorts again with `FindingSorter` (deterministic; ties break by `timestamp_seconds`, then by the model's original order), so the model's sort is a convenience, not something we depend on.

## 9. Geometry and annotation
- `NormalizedBox(ymin,xmin,ymax,xmax)` in 0–1000 → `PixelRect` on the extracted `CGImage` size (`x = xmin/1000 * width`, `y = ymin/1000 * height`).
- `ArrowGeometry.outlineRect(box:imageSize:)`: the drawn box gets a 2 % margin per side and is at least 20 % of the short image side each way, so it does not crowd a small defect; it stays inside the photo where possible and always contains the model's box. The arrow is placed against this drawn box.
- `ArrowGeometry.callout(box:imageSize:) -> Arrow(tail, tip)`:
  Pixel coordinates use a top-left origin (`ymin = 0` is the top edge).
  1. Rank the four sides by free image space beyond the box edge. Ties break in the order top, left, right, bottom.
  2. The tip sits at the middle of that box edge, offset outward by a gap (≈ 1.5 % of the short image side) so it does not cover the defect. **The tip is never moved sideways**, so the arrow always points at the box; it must stay at least 1 px inside the image, otherwise that side fails. (Changed after the Pause A review: clamping the tip into the image inset made arrows for corner-hugging boxes point beside the box.)
  3. Tail is a fixed length away (≈ 12 % of the short side) and is clamped inside the edge inset (≈ 2 % of the short side), so the shaft may tilt slightly. If the tail would be shorter than a minimum (≈ 6 % of the short side) on this side, try the next-ranked side.
  4. Non-finite or non-positive image sizes, and non-finite boxes, produce no arrow. If **no side** has room (box covers most of the frame, or all four sides fail step 3), draw **no arrow**: render only a thin box outline. An arrow into the middle of a huge box would cover the defect, which is an anti-goal.
- Rendering (app target): `UIGraphicsImageRenderer` draws the arrow (severity-colored with a white outline for contrast) plus an optional thin box outline onto the frame. No `GeometryReader` mapping anywhere. The frame orientation is already correct because of `appliesPreferredTrackTransform`.

## 10. UI (M1)
- **Home:** list of runs (date, finding count, worst severity) + "New inspection" (PhotosPicker; camera capture optional/secondary).
- **Processing:** stage progress, retry button on failure, works offline until upload.
- **Report:** header summary (counts by severity), cards in sorted order: severity color band, component, measured value, customer summary, annotated frame, tech transcript in a disclosure.
- **Prompt Playground (hidden: long-press the Home title):** edit system instruction, model ID ("List models" button), `fps`, thinking mode (valid options change with the model), optional temperature, optional `mediaResolution`, Pass 2 concurrency; "Re-run Pass 1" on the cached upload (re-upload only if expired); show raw request/response and timings (the request is read from `r<N>/pass1.call.json`, the redacted call log Pass 1 writes next to `pass1.json`; the response is `rawResponse` in `pass1.json`); "Reset to default". Overrides persist in `UserDefaults`.

## 11. Secrets
`Secrets.xcconfig` (gitignored, in `.aiexclude`) defines `GEMINI_API_KEY`; Info.plist reads it as a build setting. `Secrets.example.xcconfig` is committed with a placeholder. Never log the key; redact it from the Playground's raw-request view.

## 12. Testing
- `MechViewKit` (swift test on macOS, TDD): box→pixel conversion including y/x order, arrow placement for centered/edge/corner/tiny/huge boxes (including the no-room outline-only case, tip clamping and tie-breaks, portrait and landscape), sorter (including timestamp tie-break), JSON decoding (valid, partial, malformed, `{"findings": []}`), invalid `box_2d` (out of range, ymin ≥ ymax, wrong count, null), upload staleness (47 h rule), prompt part ordering, resume-stage logic, revision folders (Playground rerun leaves old revision intact), client-assigned IDs, atomic writes, 429 backoff and concurrency cap, and that the API key never appears in logged or displayed requests.
- App target: small unit tests for the pipeline with a fake `GeminiClient` (including reentrancy: second Retry while running does nothing); frame extraction checked against a short portrait clip; export orientation check for portrait sources recorded at 0°, 90°, 180° and 270° rotation (output must display upright 720×1280); manual runs on the validation matrix.

### Validation matrix (my proposal; the owner mentioned a "4-clip matrix" without defining it)
1. Portrait, quiet, clear measurements (brakes + tires + battery): baseline.
2. Portrait, noisy shop, mumbled narration.
3. Landscape, fast pan and small target (compare `fps` 1.0 vs 2.0).
4. Mixed: spoken DTC code, a qualitative finding with no measurement, and a green-only item; ≥ 2 min long.
5. (Added after the Prompt 2 review) Zero-defect, low light: the mechanic says everything is fine, or says almost nothing. Tests hallucination resistance (expect `{"findings": []}` or only greens the mechanic named).
Pass criteria: all spoken findings captured, no invented findings, severity matches the thresholds, ≥ 90 % of arrows land on the right part, nothing rotated.

## 13. Open items for Gate 2 (Gemini verification)
Resolved by Prompt 1 (2026-12-18, see `docs/GEMINI_FEEDBACK.md`): `thinkingLevel` values; `videoMetadata.fps` placement and range; `responseJsonSchema` vs `responseSchema`; `box_2d` works with structured output; Files API headers, envelopes and 48 h expiry; `mediaResolution` costs; free-tier data-use terms (free tier content may be used for training and human review, so own test videos only); async frame-extraction recipe; `export(to:as:)`.

Still **[UNVERIFIED]**, to be settled by running the app: (1) `gemini-4-hydrogen` free-tier availability (use the Playground "List models" button); (2) whether Hydrogen really ignores `temperature`; (3) sub-second timestamp accuracy at 1 vs 2 FPS; (4) whether `AVAssetExportPreset1280x720` yields an upright 720×1280 portrait clip (asserted in code, §6.0); (5) exact free-tier RPM/TPM/RPD (read from AI Studio); (6) the `tools` combination caveats, which only matter for M4.

Prompt 2 review (VS Code Gemini, 2026-12-18, raw text in `docs/GEMINI_FEEDBACK.md`): all must-fix items were checked against this spec and adopted (revisions and atomic writes, upload-record-first, client-assigned IDs, Sendable/isolation rules, reentrancy guard, arrow edge cases, Pass 1 prompt gaps, cross-doc naming). Of the suggestions, adopted: skip-completed Pass 2 on retry, the extra tests, the 5th clip, the `InspectionReport` wrapper, the `RequestAuthorizer`, and raw-response return. Deferred: local sharpness selection (§6.4).

## 14. Left to the builder
File/type names inside the package, SwiftUI view composition, color palette, arrow styling details, progress copy, error wording, and test fixtures, within the rules above.

## 15. Enterprise architectural seams
Direction (owner, 2026-12-19; see `docs/ROADMAP.md`): MechView is meant to grow into an enterprise B2B DVI platform (M2 v1.0 solo, M3 v2.0 team SaaS, M4 v3.0 enterprise) without rewrites. M1 scope does NOT change: nothing below is built in M1 unless marked "present". These four seams are the only forward-looking constraints on M1 code. Status as audited on 2026-12-19 against the finished Gate 4 code:

1. **Scoping metadata (multi-tenant entity IDs).** Inspections should be able to carry optional scoping fields (`organizationId`, `locationId`, `technicianId`, `vehicleId`, `repairOrderNumber`) that default to local/empty values in M1. They belong on the inspection record (`RunState`/report wrapper), NOT on `Finding`, which is the Gemini output schema. Status: **missing** (additive optional fields; Bucket A). Present: UUID run ids, `schemaVersion` on state and report, finding ids unique per run.
2. **Non-destructive, editable annotations.** The raw extracted frame and the annotation data are persisted separately from the baked image, so a later editor can change them and re-render. Status: **partially present**: `r<N>/frames/<id>.jpg` (raw), `r<N>/pass2/<id>.json` (normalized `box_2d`, found, used timestamp) and the original/compressed video are kept; the baked `annotated/<id>.jpg` is derived. Update 2026-12-22: text, severity, measured-value and removal edits are stored in `r<N>/edits.json` and merged by `ReportEdits.merge` (square and frame editing is Draft Editor stage 2). **Missing:** a mutable `Annotation` model (arrow tail/tip, optional label, `isUserEdited`), an edits overlay (summary/severity overrides) that leaves `pass1.json` as the immutable raw AI answer, and the box in `report.json` (Bucket A for the model types, Bucket B for any renderer/pipeline change).
3. **Lifecycle and audit timestamps.** An `InspectionStatus` (`draft`, `techSubmitted`, `advisorReview`, `sentToCustomer`, `customerResponded`, `archived`) kept SEPARATE from `RunStage` (pipeline progress), plus `updatedAt`. Status: **missing** (`createdAt` present). Adding optional fields is Bucket A; stamping `updatedAt` inside `InspectionStore.update` changes store behaviour and tests, so it is Bucket B.
4. **Protocol boundaries.** Status: **present** for `GeminiClient` + `RequestAuthorizer` (key, endpoint and model are config; paid tier/Vertex is a swap), the default-empty `tools` hook on `GeminiRunConfig` (M4 File Search), `InspectionStore` behind view models, and `FrameProviding`/`VideoCompressing`/`Annotating` pipeline protocols. **Missing, deliberately:** `VehicleEnrichmentProvider` (M2), `ShopSystemAdapter` (M4) and an entity-level `InspectionRepository` (the current store is run-folder/file oriented; a cloud store would add an entity layer on top, Bucket B). M1 assumes no single shop or vehicle in code; it simply has no vehicle or shop concept yet.

Discipline: additive optional fields with defaults are acceptable; structural refactors wait until the owner approves them (after the M1 validation). Never hard-code one-shop/one-vehicle/one-user assumptions into new code.

M2 slice 1 (vehicle on the report: VIN decode and model-level recalls, `vehicle.json`, `RunState.scope.vehicleId`) is specified in `docs/superpowers/specs/2026-12-19-m2-vehicle-slice1-design.md`; it uses seam 1 (scope) and seam 4 (`VehicleDataProvider`) above. The VIN is never sent to Gemini.

M2 slice 1b (getting the VIN from a photo or the walkaround video, on-device Apple Vision, never sent to an AI service) is specified in `docs/superpowers/specs/2026-12-19-m2-vin-capture-design.md`.
