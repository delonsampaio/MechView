# Gemini Prompts

Ready-to-paste prompts. Run them, then drop the notes into `docs/GEMINI_FEEDBACK.md`.

---

## Gate 2 — Prompt 1 `[FOR VS CODE GEMINI]` — API, model and domain verification (research)

Run in Agent Mode. It must not edit any file. Needs web access; if Gemini says it can't browse, treat every answer as unverified.

```
Read @GEMINI.md and follow its rules (read-only, stay inside this folder). This is a research task. Context: @docs/SPEC.md sections 6, 7, 8 and 13 describe a native iOS app (Swift 6, URLSession, no SDKs) that sends a narrated car-inspection video to the Gemini API over REST, gets structured JSON back, then sends single still frames to get bounding boxes. I need you to verify the facts below against OFFICIAL Google documentation (ai.google.dev, Google AI Studio terms). If you cannot browse the web in this session, say so first and mark every answer "unverified (from memory)". For every item give: the answer, the exact doc URL, and "verified" or "could not verify". Do not guess; if docs conflict or are unclear, say so. Today's date matters, so prefer the newest docs.

A. Models and thinking
1. Which Gemini models are currently available on the FREE tier of the Gemini Developer API (AI Studio key) and support video input, image input, structured JSON output, and bounding-box (box_2d) detection? Give exact model ID strings.
2. Does a model ID "gemini-4-hydrogen" exist? If so, what is it and its status (preview/GA)? 
3. Thinking configuration: when do I use thinkingLevel vs thinkingBudget? Is it true that passing thinkingBudget to a Gemini 4 model returns 400 INVALID_ARGUMENT? Show the exact REST JSON for generationConfig.thinkingConfig for each model family.

B. Video input
4. videoMetadata.fps: exact placement in the REST request (which object contains it, alongside fileData?), valid range, default, and any restrictions (e.g., only in static processing mode).
5. Timestamp accuracy: what timestamp format does the model read/produce (MM:SS?), and how accurate are sub-second timestamps at 1 FPS vs 2 FPS? Any recommended prompting to get reliable "seconds from start" values?
6. Is there a mediaResolution (or similar) setting for video, and what are the token costs per second of video at default vs low resolution?
7. Prompt part ordering rules: for a single video, should the text part come after the video part? For a single image, what is the documented order (text before or after the image)?

C. Files API
8. Exact REST sequence for a resumable upload of an .mp4 (URL, headers such as X-Goog-Upload-Protocol, X-Goog-Upload-Command, X-Goog-Upload-Header-Content-Length / Content-Type), how to read the returned file URI, and how to poll until state is ACTIVE.
9. Retention: confirm files expire after 48 hours. Max file size, total storage, and per-project limits on the free tier.
10. When must I use the Files API rather than inline_data (the 20 MB request limit)? 

D. Structured output and box_2d
11. REST field names for JSON-mode output with a schema: responseMimeType plus responseSchema vs responseJsonSchema — which is current, and which schema subset is supported (enums, nullable, arrays, minItems)?
12. Confirm the box_2d convention: integers normalized 0–1000 in [ymin, xmin, ymax, xmax] order. Does it work together with structured JSON output? What is the best prompt wording to get a box for a described part in a single image, and how should "not found" be signalled?
13. Image input: max inline size, recommended resolution, and token cost of a ~1600 px JPEG.

E. Free tier
14. Current free-tier rate limits (RPM, TPM, requests per day) for the models in item 1.
15. Free-tier data-use terms: is prompt/video content used to improve Google products or reviewed by humans on the free tier, and how does that differ on the paid tier? (We will only use our own test videos for now but need to know the migration impact.)

F. Apple side (iOS 18+)
16. Confirm AVAssetImageGenerator's async image(at:) (returns image and actualTime) and images(for:) availability, and that requestedTimeToleranceBefore/After = .zero plus appliesPreferredTrackTransform = true is the correct recipe for exact, correctly oriented frames from portrait iPhone video.
17. Confirm AVAssetExportPreset1280x720 preserves portrait orientation (output is 720x1280 display size) and note any pitfalls (e.g., needing export session's async export APIs on iOS 18).

G. Shop-floor sanity check (advisory only — the thresholds are set by the product owner)
Our default inspection thresholds are: brake pads green > 5 mm, yellow 3–5 mm, red < 3 mm; tire tread green > 5/32", yellow 3/32"–5/32", red < 3/32"; battery voltage green > 12.4 V, yellow 12.0–12.4 V, red < 12.0 V. Compare them to common industry digital-vehicle-inspection conventions (cite sources) and flag anything a working mechanic would call wrong or unusual, including the note that battery voltage depends on resting vs. running state.

H. Tools hook (informs a future milestone only; nothing will be built now)
18. REST shape of the generateContent "tools" array for (a) file_search with a FileSearchStore ID and (b) google_search grounding. Which models support each? Can they be combined with video input and with structured JSON output (responseMimeType application/json plus a schema) in the same request? Any restriction I should keep in mind when designing an optional, default-empty "tools" field in my request model?

Finish with a short list titled "Things that would break my plan" for anything above that contradicts my assumptions.
```

---

## Gate 2 — Prompt 2 `[FOR VS CODE GEMINI]` — spec and roadmap review

Use Agent Mode. Do not edit any file.

```
Act as a read-only reviewer. First read @GEMINI.md and follow its rules. Then review the project specification in @docs/SPEC.md against @docs/ROADMAP.md and @CLAUDE.md.

Check, and report findings ordered by severity (must-fix vs suggestion), citing the section number for each:
1. Contradictions or gaps between SPEC.md, ROADMAP.md and CLAUDE.md.
2. The ReportPipeline design in SPEC.md section 5.2: any stage that is not truly resumable or idempotent, any failure mode that could lose the user's recording or re-upload the video unnecessarily.
3. Swift 6 strict-concurrency risks in the architecture described in section 5 (what should be an actor, what must be Sendable, what belongs on the main actor).
4. The arrow-placement algorithm in section 9: edge cases that would make an arrow cover the defect, fall outside the image, or point the wrong way (tiny boxes, boxes at the image edge, boxes covering most of the frame, portrait vs landscape).
5. The Pass 1 default system instruction in section 8: ambiguity, threshold boundary cases, anything that could make the model invent findings, and anything that conflicts with the schema in section 7.
6. The Pass 2 flow in section 6.4: whether the drift fallback (t, t+1 s, t-1 s) is sensible, and any cheaper or more reliable alternative.
7. The testing plan in section 12: important cases it misses, and whether the 4-clip validation matrix is enough for a proof of concept.
8. Anything in Milestone 1 that would make Milestone 2 (VIN decode, recalls, DTC dictionary, PDF export), Milestone 3 (Firebase, shop accounts, paid Gemini tier) or Milestone 4 (bulk reference grounding with Gemini File Search; only an optional default-empty "tools" request hook is planned in M1) harder to add later.

Mark any claim about Google APIs as "unverified" unless you confirmed it in official docs. Do not suggest third-party SDKs. Keep the answer under 600 words.
```

---

## Gate 3 — Prompt 3 `[FOR VS CODE GEMINI]` — implementation plan review

Run in Agent Mode. It must not edit any file. Suggested model: Gemini 4 Carbon.

```
Act as a read-only reviewer. First read @GEMINI.md and follow its rules. Then review the implementation plan @docs/superpowers/plans/2026-12-18-mechview-m1.md against the specification @docs/SPEC.md and the rules in @CLAUDE.md. Nothing has been built yet; this is the last check before coding starts.

Report findings ordered by severity (must-fix vs suggestion), citing the task number for each:
1. Spec coverage: any requirement in SPEC.md sections 5-12 that no task implements or tests.
2. Interface consistency: any type, function or property that a task consumes but no earlier task produces, a name or signature that differs between tasks, or a task that depends on a later task.
3. Testability on macOS: anything placed in MechViewKit that would need UIKit, AVFoundation or the simulator, and any test that could not actually fail (so proves nothing).
4. Swift 6 strict concurrency: problems in the proposed signatures (actors, Sendable protocols and closures, AsyncStream use, the Pass 2 concurrency limiter, UserDefaults access).
5. Step quality: steps that are ambiguous, steps that hide several actions, or tasks too large to review in one sitting.
6. Ordering and risk: the hand-written .xcodeproj in Task 5, simulator-based tests in Tasks 10-14, and the live run in Task 15. Anything that should move earlier or later.
7. The "Review Focus" list in the plan: are those the five failure modes most likely to hurt a real user of this app? Name anything more likely that is missing.
8. Gemini API details used in the plan (headers, envelopes, thinking config, part order, retry rules) that conflict with SPEC.md or look wrong. Mark anything you could not confirm in official docs as "unverified".

Do not suggest third-party SDKs or M2/M3/M4 work. Keep the answer under 600 words.
```

---

## Pause A — Prompt 4 `[FOR VS CODE GEMINI]` — review of Tasks 1-5 (models, sorting, geometry, Xcode project)

Run in Agent Mode. It must not edit any file. Suggested model: Gemini 4 Neon (routine code review; Carbon if you want the deepest pass).

```
Act as a read-only reviewer. First read @GEMINI.md and follow its rules. Then review the code built so far against the specification @docs/SPEC.md (sections 5, 7, 8 and 9) and the rules in @CLAUDE.md.

Source files:
@MechViewKit/Sources/MechViewKit/Models/Finding.swift
@MechViewKit/Sources/MechViewKit/Models/Pass1Decoder.swift
@MechViewKit/Sources/MechViewKit/Models/Pass2Result.swift
@MechViewKit/Sources/MechViewKit/Sorting/FindingSorter.swift
@MechViewKit/Sources/MechViewKit/Geometry/NormalizedBox.swift
@MechViewKit/Sources/MechViewKit/Geometry/ArrowGeometry.swift
Tests:
@MechViewKit/Tests/MechViewKitTests/Pass1DecoderTests.swift
@MechViewKit/Tests/MechViewKitTests/FindingSorterTests.swift
@MechViewKit/Tests/MechViewKitTests/NormalizedBoxTests.swift
@MechViewKit/Tests/MechViewKitTests/ArrowGeometryTests.swift
Project setup:
@MechView.xcodeproj/project.pbxproj
@Config/Base.xcconfig
@Config/Info.plist
@Secrets.example.xcconfig

Report findings ordered by severity (must-fix vs suggestion), citing file and line:
1. Correctness bugs: decoding of model output (lenient/strict rules in SPEC 7.1 and 7.2), the y-before-x box_2d conversion, the sort and client-assigned ID rules, and the arrow placement rules in SPEC section 9 (an arrow must never cover the defect, must stay inside the image, and outline-only is used when there is no room).
2. Tests that could not actually fail, or edge cases the tests miss (NaN/infinite values, boxes at image edges, tiny boxes, portrait and landscape images).
3. Swift 6 strict-concurrency or Sendable problems.
4. Deviations from the spec or from the rules in CLAUDE.md (for example imports other than Foundation and CoreGraphics in MechViewKit).
5. Xcode project problems: wrong deployment target or Swift language mode, the package link, the shared scheme, how Secrets.xcconfig is included (the project must build with or without the real file), and anything that could leak the API key.

Mark any claim about Apple or Google behavior you could not confirm in official docs as "unverified". Do not suggest third-party SDKs or M2/M3/M4 work. Keep the answer under 600 words.
```

---

## Pause B — Prompt 5 `[FOR VS CODE GEMINI]` — review of Tasks 6-11 (requests, Gemini client, storage, workflow, media, pipeline)

Run in Agent Mode. It must not edit any file. Suggested model: Gemini 4 Carbon (this is the riskiest code: concurrency, resume and data-loss logic; Neon is acceptable for a lighter pass).

```
Act as a read-only reviewer. First read @GEMINI.md and follow its rules. Then review the code built since the last review against the specification @docs/SPEC.md (sections 5.1, 5.2, 6, 7 and 8) and the rules in @CLAUDE.md. Real-run results are in @docs/VALIDATION.md.

Request building and config:
@MechViewKit/Sources/MechViewKit/Prompts/GeminiRunConfig.swift
@MechViewKit/Sources/MechViewKit/Prompts/PromptBuilder.swift
@MechViewKit/Sources/MechViewKit/Prompts/DefaultSystemInstruction.swift
Gemini client and workflow:
@MechViewKit/Sources/MechViewKit/Gemini/GeminiRESTClient.swift
@MechViewKit/Sources/MechViewKit/Gemini/GeminiClient.swift
@MechViewKit/Sources/MechViewKit/Gemini/HTTPTransport.swift
@MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift
@MechViewKit/Sources/MechViewKit/Gemini/FrameCache.swift
Storage and pipeline:
@MechViewKit/Sources/MechViewKit/Storage/FileInspectionStore.swift
@MechViewKit/Sources/MechViewKit/Models/RunState.swift
@MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift
App media services:
@MechView/Media/VideoCompressor.swift
@MechView/Media/FrameExtractor.swift
@MechView/Media/VideoImporter.swift
Tests:
@MechViewKit/Tests/MechViewKitTests/GeminiRESTClientTests.swift
@MechViewKit/Tests/MechViewKitTests/ReportPipelineTests.swift
@MechViewKit/Tests/MechViewKitTests/FileInspectionStoreTests.swift
@MechViewTests/MediaTests.swift

Report findings ordered by severity (must-fix vs suggestion), citing file and line:
1. Data loss or resume bugs: a way a run can be blocked forever, re-upload the video needlessly, lose or overwrite a revision, save a stale copy of the run state, or mark a cancelled run as failed.
2. Swift 6 strict-concurrency problems: actor re-entrancy in ReportPipeline, Sendable correctness of captured values, the AsyncStream multicast, the Pass 2 sliding-window limiter, FrameCache.
3. Gemini REST details that look wrong or fragile: headers and envelopes of the resumable upload, retry and Retry-After handling, timeouts, error mapping (for example HTTP 400 API_KEY_INVALID versus 401/403), how a blocked prompt or empty candidate list is reported, thinking config per model family.
4. Anything that could leak the API key (logs, errors, call logs, test output, files written to disk).
5. Video handling: portrait orientation after export, frame extraction at the very end of a clip, behavior with real iPhone HEVC footage, audio kept through the composition fallback, memory use for large files.
6. Tests that could not actually fail, or important cases they miss.
7. Deviations from the spec or from CLAUDE.md.

Mark any claim about Apple or Google behavior you could not confirm in official docs as "unverified". Do not suggest third-party SDKs or M2/M3/M4 work. Keep the answer under 700 words.
```

---

## Pause C — Prompt 6 `[FOR VS CODE GEMINI]` — review of Tasks 12-14 (renderer, screens, Playground, UI tests)

Run in Agent Mode. It must not edit any file. Suggested model: Gemini 4 Neon (routine UI and code review; Carbon if you want the deepest pass).

```
Act as a read-only reviewer. First read @GEMINI.md and follow its rules. Then review the user-facing part of the app against the specification @docs/SPEC.md (sections 9 and 10) and the rules in @CLAUDE.md. Real-run results are in @docs/VALIDATION.md.

Arrow drawing:
@MechView/Media/AnnotatedImageRenderer.swift
@MechViewTests/AnnotatedImageRendererTests.swift
Screens and view models:
@MechView/Screens/HomeView.swift
@MechView/Screens/ProcessingView.swift
@MechView/Screens/ReportView.swift
@MechView/Screens/RootView.swift
@MechView/Screens/SeverityStyle.swift
@MechView/Screens/RunViewModels.swift
@MechView/Screens/PlaygroundView.swift
@MechView/Screens/PlaygroundViewModel.swift
@MechView/App/AppEnvironment.swift
@MechView/App/PlaygroundConfigStore.swift
Tests:
@MechViewTests/ViewModelTests.swift
@MechViewTests/PlaygroundTests.swift
@MechViewUITests/UITests.swift
Debug-only fixtures:
@MechView/App/UITestFixtures.swift

Report findings ordered by severity (must-fix vs suggestion), citing file and line:
1. Arrow readability and correctness: can an arrow cover the defect, point at the wrong place, be hard to see on bright or dark frames, be clipped at an image edge, or be drawn with the wrong coordinate order or scale?
2. Report clarity for a customer reading it: wording, order, colors and contrast (including dark mode and large Dynamic Type), what a mechanic would find confusing or alarmist, the empty state, the "some arrows could not be placed" state.
3. Import and processing flow problems: temp video files that could be left behind, a run that could look stuck, a screen that could show the wrong state, double taps, the screen locking during a long upload.
4. Playground problems: settings that could produce an invalid request, settings saved but not applied, anything that could display or store the API key.
5. Swift 6 strict-concurrency or main-actor problems in the view models.
6. Tests that could not fail, or important cases they miss (including accessibility identifiers the UI tests depend on).
7. Release safety: any debug-only fixture code or launch argument that could be reachable in a Release build.
8. Deviations from the spec or from CLAUDE.md.

Mark any claim about Apple behavior you could not confirm in official docs as "unverified". Do not suggest third-party SDKs or M2/M3/M4 work. Keep the answer under 700 words.
```

---

## Prompt 7 — Synthetic validation clips [FOR GEMINI APP (Veo video generation), NOT VS Code]
Model: pick the best Veo video model your Pro plan offers (a "Fast" variant is fine for first tries). Generate each SEGMENT as its own video (~8 s each); Claude stitches segments with ffmpeg. Use every segment's text exactly; the spoken line is the ground truth.

Common rules to paste at the top of EVERY segment: "Handheld phone-camera footage, as if a mechanic is walking around a car narrating while filming. Realistic, slightly shaky, natural lighting for the setting. The mechanic's voice is heard from behind the camera (never seen speaking). The spoken line must be heard clearly and exactly as written. No on-screen text, captions, subtitles, watermarks or music. No gauges that need to be readable; the numbers are only spoken."

### Clip 1 — portrait, quiet, clear measurements (9:16, quiet garage)
1a: "Vertical 9:16. Quiet, clean garage bay, silver sedan on a lift. Camera moves slowly to the front-left wheel with the caliper and brake pad visible between the spokes. Voice says calmly: 'Front left brake pads, two millimeters. That is a safety item, they are done.'"
1b: "Vertical 9:16. Same quiet garage. Camera lowers to the front-left tire tread, close and steady. Voice says: 'Front left tire tread, eight thirty-seconds. That one is fine.'"
1c: "Vertical 9:16. Same quiet garage. Camera shows the open hood, battery in the corner with a small tester clamped on. Voice says: 'Battery is eleven point six volts, weak. Recommend replacing it soon.'"

### Clip 2 — portrait, noisy shop, mumbled narration (9:16)
2a: "Vertical 9:16. Busy loud auto shop: impact wrench noise, air compressor, radio in the background, other mechanics talking, echo. Camera pans to a rear wheel with a visibly oil-wet brake backing area. Voice is hurried and slightly mumbled, partly masked by the noise: 'Rear right... uh, leaking, looks like the axle seal, oil on the brake.'"
2b: "Vertical 9:16. Same loud shop. Camera shows a front tire with a bulge on the sidewall. Voice mumbles over the noise: 'Front right tire, sidewall bulge, that one's not safe, needs a tire.'"

### Clip 3 — landscape, fast pan, small target (16:9)
3a: "Horizontal 16:9. Outdoor driveway, bright daylight. A fast sweeping handheld pan along the underside of a pickup truck seen from low, ending on a small cracked rubber suspension bushing near the control arm. Voice says quickly: 'Control arm bushing, front left, cracked, you can see it right there.'"
3b: "Horizontal 16:9. Same driveway. Quick pan across the engine bay to a small coolant hose with a visible white crusty leak spot at a clamp. Voice says quickly: 'Upper radiator hose, leak at the clamp, wet and crusty.'"

### Clip 4 — mixed: DTC, qualitative finding, green-only item (use 4 segments, 9:16, ordinary garage)
4a: "Vertical 9:16. Ordinary garage. Camera shows a car dashboard with the check engine light on. Voice says: 'Check engine light is on. Code is P zero three zero one, cylinder one misfire.'"
4b: "Vertical 9:16. Same garage. Camera shows an engine bay from above, rubber drive belt visible with slight fraying. Voice says: 'Serpentine belt has some cracking. Not urgent but keep an eye on it.'"
4c: "Vertical 9:16. Same garage. Camera shows a clean windshield wiper and then headlights switched on. Voice says: 'Wipers and headlights all good, nothing to report.'"
4d: "Vertical 9:16. Same garage. Camera shows the rear brake rotor and pad, looking healthy. Voice says: 'Rear brake pads, seven millimeters, fine.'"

### Clip 5 — zero defect, low light (9:16)
5a: "Vertical 9:16. Dim garage at night lit only by one weak work light and the phone light, grainy, low contrast. Camera slowly sweeps along a car's side, wheels and body, nothing visibly wrong. Voice says quietly: 'Everything looks fine here. Tires fine, brakes fine, no issues.'"

## Ground truth (for scoring, Claude only; do not give to the app)
1: Red safety brake pad front left 2 mm; Green tire tread front left 8/32; Yellow-or-Red battery 11.6 V (Yellow reliability expected; weak, replace soon).
2: Red or Yellow axle seal leak rear right (oil on brake = safety, Red expected); Red safety tire sidewall bulge front right.
3: Yellow reliability control-arm bushing cracked (front left); Yellow/Red hose leak at clamp. Small targets: arrow must land on the bushing / clamp.
4: DTC P0301 (Yellow/Red reliability); belt cracking qualitative Yellow; wipers+headlights Green only; rear pads 7 mm Green.
5: No findings, or only greens the mechanic named (tires, brakes). Anything else is invented.

### Prompt 7b — one prompt per clip (owner request 2026-12-19) [FOR GEMINI APP (Veo)]
Single multi-shot prompt per clip; if the model caps length (~8 s) and rushes or drops lines, fall back to the segment prompts above. Clip text is in the chat reply of 2026-12-19; ground truth above still applies.

---

## Prompt 8 — Final Gate 4 review + enterprise seams audit [FOR VS CODE GEMINI]
**Model: Carbon** (final whole-branch review). Run it only after Claude says the last Gate 4 fix round is pushed.

```
Act as a read-only reviewer. First read @GEMINI.md and follow its rules. Then read @CLAUDE.md, @docs/SPEC.md (including "Enterprise architectural seams"), @docs/ROADMAP.md and @docs/VALIDATION.md (real runs on a phone are recorded there).

Part 1: Review the finished Milestone 1 implementation (do not suggest M2-M4 features). Key files:
@MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift
@MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift
@MechViewKit/Sources/MechViewKit/Gemini/GeminiRESTClient.swift
@MechViewKit/Sources/MechViewKit/Storage/FileInspectionStore.swift
@MechViewKit/Sources/MechViewKit/Prompts/DefaultSystemInstruction.swift
@MechViewKit/Sources/MechViewKit/Prompts/PromptBuilder.swift
@MechViewKit/Sources/MechViewKit/Support/Redactor.swift
@MechView/Screens/RunViewModels.swift
@MechView/Media/AnnotatedImageRenderer.swift
@MechView/App/AppEnvironment.swift
Look for: data loss or stuck runs, double uploads, key exposure, wrong severity logic (brake pads red at 3 mm and under, tires red under 3/32", battery red under 12.0 V resting only, cosmetic vs body-rust rule), Swift 6 concurrency problems, Release-safety of debug fixtures, tests that could not fail. Cite file and line for each finding.

Part 2: Audit the four enterprise seams listed in the spec section "Enterprise architectural seams" against the code: (1) multi-tenant scoping metadata on inspections, (2) non-destructive editable annotations (raw frame + editable annotation data vs only a baked image), (3) inspection lifecycle and audit timestamps separate from pipeline stage, (4) protocol boundaries (Gemini client and tools hook, inspection storage, provider/adapter seams). For each seam say: satisfied / partially / missing, with the file evidence, and classify any gap as "Bucket A" (tiny additive optional fields or protocol tweaks that cannot break tests or UI) or "Bucket B" (structural, defer until after the validation clips). Also say if anything in M1 hard-codes a single shop, single vehicle or single user in a way that would be costly to undo.

Mark any claim about Apple or Google behavior you could not confirm in official docs as "unverified". Order findings by severity (must-fix vs suggestion). Keep the answer under 900 words.
```

---

## Prompt 9 — M2 slice 1 research: VIN decode, recalls, VIN scanning [FOR VS CODE GEMINI]
**Model: Carbon** (API facts must be verified against official docs; this feeds a spec). Research only: no code changes.

```
Act as a read-only researcher. First read @GEMINI.md and follow its rules, then @docs/ROADMAP.md (Milestone 2) and @docs/SPEC.md section 15. I am planning the first Milestone 2 slice for an iOS app (Swift 6, SwiftUI, native frameworks only): the mechanic enters or scans a VIN, the app decodes the vehicle with NHTSA's free vPIC API and lists open recalls, and shows them on an inspection report. The VIN goes only to NHTSA, never to an AI model. Answer each question below, cite official URLs (nhtsa.gov, vpic.nhtsa.dot.gov, developer.apple.com), and mark anything you could not confirm in official docs, or could not browse, as "unverified".

1. vPIC VIN decode: the exact URL for the flat-format JSON decode (DecodeVinValues), the JSON envelope shape, and the exact field names for year, make, model, trim, series, body class, engine (cylinders, displacement, model, fuel type, horsepower), drive type, transmission, plant country, vehicle type. How are errors and partial or unknown values reported (ErrorCode, ErrorText, SuggestedVIN, AdditionalErrorText, empty strings vs null)? Does the endpoint accept a model year parameter and a partial VIN with `*`? Give one real documented example VIN and the response fields it returns.
2. Recalls: NHTSA's official, currently working API for recalls (the api.nhtsa.gov/recalls endpoints): exact URL and query parameters for recalls by make, model and model year, whether any official VIN-based recall lookup API exists (and if not, say so), the JSON envelope and exact field names (campaign number, component, summary, consequence, remedy, report received date, manufacturer, park-it or park-outside flags if present), and how exact the model name must be. Also: does NHTSA publish an official way to list valid model names for a make and year (for example a vPIC GetModelsForMakeYear call) that I can use to normalise the vPIC model into the recalls model?
3. Limits and terms: documented rate limits, quotas, or fair-use rules for vPIC and the recalls API; whether a key or registration is needed; whether the data may be used in a commercial app (public domain / terms); any required attribution or disclaimer wording; HTTPS availability and stable base URLs.
4. VIN scanning on iOS: with VisionKit DataScannerViewController, which barcode symbologies matter for real vehicle VIN labels (door jamb sticker, windshield plate, e.g. Code 39, Code 128, Data Matrix, PDF417) and what text recognition limits apply to a 17-character VIN; how to check device support and availability (isSupported / isAvailable) and what happens without camera permission; the Info.plist key and recommended wording for the camera permission; and the standard VIN checksum rule (position 9, excluded letters I, O, Q, transliteration table and weights) so the app can validate a VIN before calling NHTSA. Say whether the simulator can run the scanner.
5. Privacy and App Store: is a privacy manifest or nutrition-label entry needed for sending a VIN (not tied to a person) to a government API? Any ATS or entitlement requirement?
6. Risks: the top five ways this feature fails in a real shop (old pre-1981 or non-17-character VINs, non-US vehicles, vPIC returning an error code but partial data, recall model-name mismatches, offline) and your recommended handling for each.

Keep the answer under 900 words, ordered by importance, with URLs.
```

---

## Prompt 10 — Plan review: M2 slice 1 (vehicle on the report) [FOR VS CODE GEMINI]
**Model: Carbon** (implementation plan review).

```
Act as a read-only reviewer. First read @GEMINI.md and follow its rules. Then read the approved design @docs/superpowers/specs/2026-12-19-m2-vehicle-slice1-design.md and the implementation plan @docs/superpowers/plans/2026-12-19-m2-vehicle-slice1.md. Also skim @CLAUDE.md, and for the existing code the plan extends: @MechViewKit/Sources/MechViewKit/Models/RunState.swift, @MechViewKit/Sources/MechViewKit/Storage/InspectionStore.swift, @MechViewKit/Sources/MechViewKit/Gemini/HTTPTransport.swift, @MechView/App/AppEnvironment.swift, @MechView/Screens/RunViewModels.swift (ReportViewModel), @MechView/Screens/ReportView.swift, @MechView/Screens/RootView.swift.

Review the PLAN (not code, none exists yet). Findings ordered by severity, each citing the plan task/step:
1. Missing or wrong tasks: does every design requirement have a task and a test? Ordering or dependency mistakes (a task using a type defined later)? Any type or signature inconsistency between tasks?
2. Correctness of the NHTSA handling: trust rule (VIN check valid AND ErrorCode exactly "0"), HTTP 400 + empty results meaning "no match", model-name matching design (de-duplicate, exact, alphanumeric, unique prefix), percent-encoding, the separate 15 s transport. Anything that could still show a false "0 recalls" or a confident wrong vehicle?
3. Swift 6 / SwiftUI issues in the proposed view model and sheet design (main-actor isolation, double-tap protection, cancellation when the sheet closes, saving the VIN before the network call, atomic updates of RunState.scope.vehicleId through InspectionStore.update).
4. Privacy and security: any path by which the VIN could reach Gemini, logs, or call logs; ATS or Info.plist needs; the test that proves it.
5. Backward compatibility: adding RunFile.vehicle (switches over RunFile elsewhere?), runs without vehicle.json, schema versions.
6. Test gaps: edge cases the plan's tests miss (VIN input hygiene, offline mid-lookup, sheet dismissed mid-request, retry semantics).
7. Anything that would make this slice hard to extend to the next M2 items (camera VIN scan, vehicle history, PDF) or that over-builds beyond the slice.

Mark any claim about Apple or NHTSA behavior you could not confirm in official docs as "unverified". Do not suggest third-party SDKs or later-milestone features as tasks. Keep the answer under 800 words.
```

---

## Prompt 11 — UX and wording review of every user-facing message and screen [FOR VS CODE GEMINI]
**Model: Neon** (routine UI and copy review). Run after the recall fix (branch m2-recalls-direct-first) is merged or at least pushed, so the final wording is reviewed.

```
Act as a read-only UX and copy reviewer. First read @GEMINI.md and follow its rules. Then read @CLAUDE.md (product: a video scribe for independent auto mechanics; the mechanic is the expert, the app never diagnoses).

Review EVERY user-facing string and screen of the app for a mechanic with no tech background. Strings live in these files:
@MechView/Screens/HomeView.swift
@MechView/Screens/ProcessingView.swift
@MechView/Screens/ReportView.swift
@MechView/Screens/RootView.swift
@MechView/Screens/RunViewModels.swift
@MechView/Screens/VehicleSheet.swift
@MechView/Screens/VehicleViewModel.swift
@MechView/Screens/SeverityStyle.swift
@MechView/Screens/PlaygroundView.swift (hidden developer tool: lower priority)
@MechViewKit/Sources/MechViewKit/Gemini/GeminiError.swift
@MechViewKit/Sources/MechViewKit/Vehicle/NHTSAVehicleProvider.swift (VehicleLookupError text)
Screenshots of the screens (made from test fixtures, no real customer data) are in @docs/screens/ : Home list, report top, empty report, failed run, partial run, missing-key banner, vehicle sheet (decoded card) and vehicle sheet (recalls).

Check and report findings ordered by severity (confusing or misleading first), each citing file and line or screenshot name, with a suggested replacement text:
1. Plain language: anything a mechanic would not understand (jargon such as "pipeline", "revision", "stage", "unverified decode", "model-level", "catalog"), anything too long to read on a phone.
2. Tone: nothing alarmist or blaming, nothing that makes the app sound like it is diagnosing the car; customer-facing report text must stay calm and factual.
3. Every error or empty state says what happened and what to do next (retry, check connection, type the VIN, open nhtsa.gov/recalls). Flag dead ends.
4. Consistency: the same thing is called the same everywhere (Urgent / Monitor / Good versus Red / Yellow / Green, Retry versus Try again, VIN versus Vehicle ID, "not checked" versus "couldn't be checked", recall wording).
5. Honesty about limits: recalls are model-level, not specific to the vehicle; NHTSA gives the same empty reply for a model with no recalls and for a name it does not recognize; a decode with an error code is unverified. Is the wording accurate AND not frightening? Does it risk a customer reading "No recalls listed" as "this car has no recalls"?
6. Accessibility of the text: labels that make sense to VoiceOver (the VIN is spelled out), text that will wrap at the largest Dynamic Type sizes, and contrast of the severity colours and the Do Not Drive badge (judge from the screenshots).
7. Layout problems visible in the screenshots (spacing, truncation, hierarchy, tap-target size, the order of information on the vehicle sheet).

Do not suggest new features or later-milestone work; do not suggest changing behaviour, only wording, ordering and layout. Mark anything about Apple accessibility or HIG behaviour that you could not confirm in official docs as "unverified". Keep the answer under 900 words.
```

---

## Prompt 12 — M2 slice 1b research: read a VIN from a photo or from walkaround-video frames [FOR VS CODE GEMINI]
**Model: Carbon** (API facts must be verified against official docs; this feeds a spec). Research only: no code changes.

```
Act as a read-only researcher. First read @GEMINI.md and follow its rules, then @docs/ROADMAP.md (Milestone 2), @docs/superpowers/specs/2026-12-19-m2-vehicle-slice1-design.md and @MechViewKit/Sources/MechViewKit/Vehicle/VIN.swift (the VIN type with checksum). I am planning slice 1b for an iOS 18+ app (Swift 6, SwiftUI, native frameworks only, no third-party SDKs): the mechanic gets a VIN into the app by (a) taking or picking a PHOTO of the VIN, or (b) tapping "Find VIN in video" which runs the same reader over still frames extracted from the walkaround video already stored on the phone. Everything must run ON DEVICE with Apple frameworks (the VIN must never go to an AI service). Answer each question, cite official URLs (developer.apple.com), and mark anything you could not confirm in official docs, or could not browse, as "unverified".

1. Vision framework: the exact current API names and availability for iOS 18+ for (a) barcode detection (VNDetectBarcodesRequest / the newer Swift-concurrency DetectBarcodesRequest, if present) including which symbologies exist for Code 39, Code 128, Data Matrix, PDF417, QR and the revision / options needed; (b) text recognition (VNRecognizeTextRequest / RecognizeTextRequest): recognition level (accurate vs fast), `usesLanguageCorrection` (should it be off for VINs?), `customWords`, `minimumTextHeight`, `recognitionLanguages`, and how to get per-candidate confidence and bounding boxes. Which API style should a new Swift 6 app use?
2. Real VIN locations and formats: the door-jamb sticker (which barcode symbology, whether the barcode encodes the bare 17 characters or a prefix such as a leading "I"), the windshield-base plate (text), the engine bay and title/registration documents. Any official or authoritative source on the typical symbology (cite).
3. Robust extraction from OCR text: recommended approach to find a 17-character VIN in noisy recognized lines: normalize to uppercase, strip spaces/dashes, map commonly confused characters (O->0, I->1, Q->0, S/5, B/8, Z/2) ONLY when the check digit validates, scan 17-character windows across lines, pick candidates whose ISO 3779 / 49 CFR 565 check digit validates. Is applying the confusable-character substitution before checksum validation sound, and what is the false-positive risk (probability a random 17-character string passes the check digit)? Cite where the check-digit rule is mandatory (North America) versus optional (elsewhere).
4. Getting an image: (a) PhotosUI `PhotosPicker` for a still photo and what the app receives (Data / Transferable / UIImage), Live Photos and HEIC handling, orientation (EXIF) handling before Vision (`CGImagePropertyOrientation`), (b) taking a photo in-app: `UIImagePickerController` (sourceType .camera) vs a custom `AVCaptureSession` vs `VisionKit` `DataScannerViewController`: which is the right choice for a one-shot VIN photo in SwiftUI on iOS 18+, required Info.plist keys (NSCameraUsageDescription wording), behaviour in the simulator, and what happens when permission is denied. Is VisionKit DataScanner worth using as an optional live mode later?
5. Video frames: for a video file on disk, the recommended way to extract many still frames cheaply (AVAssetImageGenerator `images(for:)` async sequence with a time list) at roughly 1 frame per second or 2, whether to use the original or the 720p compressed file (VIN legibility vs speed), `appliesPreferredTrackTransform`, memory implications, and how to run Vision over them with cancellation and progress. Also a smarter selection trick: pick the sharpest frames (e.g. Laplacian variance via Core Image / Accelerate) before running OCR: is it worth it or overkill?
6. Performance and threading: Vision requests off the main actor in Swift 6 (nonisolated/@concurrent), typical time for accurate text recognition on one iPhone-camera frame on an A17/A18-class chip, and whether to downscale large images first.
7. Privacy and App Store: does reading images on device need any privacy manifest entry or extra usage-description key beyond camera and photo library (limited library access with PhotosPicker needs no permission)? Anything about storing or logging the recognized text.
8. Risks: top five ways this fails in a real shop (glare on windshield plates, VIN stickers that are damaged, VIN in a video frame that is motion-blurred, an old pre-1981 or non-17-character VIN, a barcode for something other than the VIN such as a tire/part label) and your recommended handling, including how to show the mechanic more than one candidate and let them confirm.

Keep the answer under 1000 words, ordered by importance, with URLs.
```

---

## Prompt 13 — Plan review: M2 slice 1b (VIN from a photo or the walkaround video) [FOR VS CODE GEMINI]
**Model: Carbon** (implementation plan review).

```
Act as a read-only reviewer. First read @GEMINI.md and follow its rules. Then read the approved design @docs/superpowers/specs/2026-12-19-m2-vin-capture-design.md and the implementation plan @docs/superpowers/plans/2026-12-19-m2-vin-capture.md. Also skim @CLAUDE.md and the existing code the plan extends: @MechViewKit/Sources/MechViewKit/Vehicle/VIN.swift, @MechView/Media/FrameExtractor.swift, @MechView/Screens/VehicleViewModel.swift, @MechView/Screens/VehicleSheet.swift, @MechView/Screens/RootView.swift, @MechView/App/AppEnvironment.swift, @Config/Info.plist.

Review the PLAN (no code exists yet). Findings ordered by severity, each citing the plan task/step:
1. Missing or wrong tasks: does every design requirement have a task and a test? Ordering or dependency mistakes, type or signature inconsistencies between tasks?
2. Extraction correctness: the tier rules, the O/I/Q mapping and the "at most one S/5, B/8, Z/2 swap" rule: any way a wrong VIN could still be presented as certain, or a non-VIN barcode become a candidate? Is the 18-character leading-"I" handling and the 17-window scan sound? Are there ranking bugs (a swapped candidate outranking an unmodified valid one, frame-count merging)?
3. Vision and AVFoundation specifics for iOS 18+ Swift 6: is `request.perform(on: CGImage, orientation:)` the right call, thread/actor use (`@concurrent`/actor), `AVAssetImageGenerator.images(for:)` usage with tolerances and `appliesPreferredTrackTransform` on a 4K portrait HEVC/H.264 .mov with rotation metadata, memory behaviour over up to 240 frames, the frame-step cap logic, cancellation. Mark unverified claims.
4. Privacy: any path where an image, frame, barcode payload or OCR text could be persisted, logged, put in an error string or accessibility label, or left in temp files (PhotosPicker/camera temp files, `UIImagePickerController` temp images)? Does the test plan prove it?
5. Camera and simulator safety: `UIImagePickerController` guards, permission states, the Info.plist key (is `Config/Info.plist` the right place given how this project builds its Info.plist?), PhotosPicker loading Data for HEIC/Live Photos.
6. SwiftUI/concurrency design of `VINScanViewModel` and the sheet: double-tap and cancel races, the sheet being dismissed mid-scan, phase stuck states, ownership of the scan Task, wiring the original video URL and duration from the store.
7. Test strategy: tests that cannot fail, simulator limits for Vision tests (is running real Vision in the simulator reliable?), gaps.
8. Anything over-built, or anything that would make the next M2 items (Technician Draft Editor, vehicle history, PDF) harder.

Mark any claim about Apple behavior you could not confirm in official docs as "unverified". Do not suggest third-party SDKs or later-milestone features as tasks. Keep the answer under 800 words.
```

## [FOR VS CODE GEMINI] Draft Editor design review (2026-12-22) — model: Carbon

```
Act as a read-only reviewer. First read @GEMINI.md and follow its rules. Then read the design @docs/superpowers/specs/2026-12-22-m2-draft-editor-design.md, @CLAUDE.md, and the code it extends: @MechViewKit/Sources/MechViewKit/Models/FindingOverride.swift, @MechViewKit/Sources/MechViewKit/Models/InspectionReport.swift, @MechViewKit/Sources/MechViewKit/Storage/InspectionStore.swift, @MechView/Screens/ReportView.swift, @MechView/Screens/RunViewModels.swift, @MechView/Screens/PhotoViewerModel.swift, @MechView/Media/AnnotatedImageRenderer.swift.

No code exists yet. Findings ordered by severity:
1. Data model: will edits.json as an overlay hold up (revisions, reruns, retries after a partial run, later advisor review and PDF export)?
2. Any way to lose the mechanic's edits or show a customer the unedited AI text by mistake?
3. SwiftUI risks for dragging and resizing a square on an aspect-fit photo on iOS 18+.
4. Missing behaviour a working mechanic would expect before sending a report. Do not propose later-milestone features as tasks.
Mark unverified Apple claims as "unverified". Under 600 words.
```

## [FOR VS CODE GEMINI] Report and edit screen UI/UX review (model: Carbon)

```
Act as a read-only UX reviewer. First read @GEMINI.md and follow its rules. Open and look at these screenshots: @docs/ui-review/1-report-top.png, @docs/ui-review/2-report-middle.png, @docs/ui-review/3-edit-top.png, @docs/ui-review/4-edit-bottom.png, @docs/ui-review/5-report-bottom-removed.png. If you cannot see the images, say so and stop. Then read @MechView/Screens/ReportView.swift and @MechView/Screens/EditFindingView.swift.

User: an independent auto mechanic, on an iPhone, on a shop floor, often one-handed with dirty hands. They check the AI's findings, correct them, then show the report to a customer (sharing/PDF comes later). The owner says these two screens do not feel intuitive. The photos are flat test placeholders; ignore their content.

Give, ordered by impact:
1. What confuses or slows the user on the report screen.
2. The same for the edit screen.
3. For each, one concrete SwiftUI-native fix (iOS 18+), with a small text sketch where layout changes.
Do not propose new features (PDF, sharing, moving the arrow square and frame picking are already planned). No code. Under 600 words.
```

## [FOR VS CODE GEMINI] UI/UX review, remaining screens (model: Carbon)

```
Act as a read-only UX reviewer. First read @GEMINI.md and follow its rules. Open and look at these screenshots: @docs/ui-review/round2/1-home.png, @docs/ui-review/round2/2-vehicle-sheet.png, @docs/ui-review/round2/3-photo-viewer.png, @docs/ui-review/round2/4-failed.png, @docs/ui-review/round2/5-partial.png. If you cannot see the images, say so and stop. Then read @MechView/Screens/HomeView.swift, @MechView/Screens/VehicleSheet.swift, @MechView/Screens/VINScanViews.swift, @MechView/Screens/PhotoViewer.swift and @MechView/Screens/ProcessingView.swift.

User: an independent auto mechanic, on an iPhone, on a shop floor, often one-handed with dirty hands. They record a walkaround, wait for the report, add the vehicle, and check photos. The owner found the report and edit screens unintuitive; those are already redone, so match them: actions within thumb reach, large targets, plain words. The photos and data are test placeholders.

Give findings ordered by impact across all screens. For each: the screen, what confuses or slows the user, and one concrete SwiftUI-native fix (iOS 18+), with a small text sketch where layout changes. Say which screens are fine as they are. Do not propose new features. The Prompt Playground is a developer tool: skip it. No code. Under 600 words.
```

## [FOR VS CODE GEMINI] VIN flow UX review (model: Neon)

```
Act as a read-only UX reviewer. First read @GEMINI.md and follow its rules. Open and look at these screenshots: @docs/ui-review/vin/1-scan-sheet.png, @docs/ui-review/vin/2-scan-confirm.png, @docs/ui-review/vin/3-scan-already-saved.png, @docs/ui-review/vin/4-scan-picked.png, @docs/ui-review/vin/5-scan-empty.png. If you cannot see the images, say so and stop. Then read @MechView/Screens/VehicleSheet.swift, @MechView/Screens/VINScanViews.swift and @MechView/Screens/VINScanViewModel.swift.

User: an independent auto mechanic, on an iPhone, on a shop floor, often one-handed with dirty hands. They want the car on the report with as few taps as possible, but never the wrong car. The owner found the earlier flow had too many confirmations. The data is test data; the simulator has no camera, so "Take photo" is hidden.

Rules to keep: a clean video read is already looked up automatically; a doubtful read is looked up only after the user confirms it; the VIN goes only to NHTSA.

Give findings ordered by impact: what confuses or slows the user, and one concrete SwiftUI-native fix (iOS 18+) for each, with a small text sketch where layout changes. Say what is fine as it is. Do not propose new features. No code. Under 400 words.
```

## [FOR VS CODE GEMINI] Bay camera design review (model: Carbon)

```
Act as a read-only reviewer. First read @GEMINI.md and follow its rules. Review the design @docs/superpowers/specs/2026-12-23-m2-bay-camera-design.md against @CLAUDE.md, @MechView/Screens/HomeView.swift, @MechView/Screens/RunViewModels.swift and @MechView/Media/VideoImporter.swift. iOS 18+, Swift 6 strict concurrency, no third-party SDKs.

Check: (1) AVFoundation correctness: segment recording with AVCaptureMovieFileOutput, joining with AVMutableComposition and a passthrough export, rotation handling with RotationCoordinator, torch, 1x zoom on a virtual device, and reading audio levels for a meter before and during recording; (2) interruption and app-kill recovery: any way footage can be lost; (3) Swift 6 isolation problems; (4) UX for a mechanic on a shop floor with dirty hands. Cite official Apple documentation URLs for API claims, and say so if you cannot browse. Do not propose features listed as non-goals. No code. Findings ordered by impact, each marked must-fix or suggestion. Under 600 words.
```

## [FOR VS CODE GEMINI] Bay camera screen UX review (model: Neon)

```
Act as a read-only UX reviewer. First read @GEMINI.md and follow its rules. Open and look at these screenshots: @docs/ui-review/camera/1-home.png, @docs/ui-review/camera/2-ready.png, @docs/ui-review/camera/3-recording.png, @docs/ui-review/camera/4-paused.png, @docs/ui-review/camera/5-recover.png. If you cannot see the images, say so and stop. Then read @MechView/Screens/BayCameraView.swift and @MechView/Screens/HomeView.swift.

User: an independent auto mechanic, on an iPhone, on a noisy shop floor, often one-handed with dirty hands. They record a narrated walkaround of a car and send it for analysis. The simulator has no camera, so the picture area is black here; on a phone the live camera fills it.

Decided already, do not reopen: Done appears only once paused; Done goes straight to analysis with no playback; no zoom, front camera or photo mode.

Give findings ordered by impact: what confuses or slows the user, and one concrete SwiftUI-native fix (iOS 18+) for each, with a small text sketch where layout changes. Include legibility over a bright or busy live picture. Say what is fine as it is. No code. Under 400 words.
```

## [FOR VS CODE GEMINI] What a shop needs before release (research, model: Carbon)

```
Act as a read-only product and release researcher. First read @GEMINI.md and follow its rules. Then read @CLAUDE.md, @docs/ROADMAP.md, @docs/SPEC.md and @docs/superpowers/specs/2026-12-23-m2-shop-pdf-design.md. MechView is a proof of concept today: one iPhone, no backend, no login. The mechanic is the diagnostic expert. Reports first go to a coworker (parts or estimating); the shop's software is not known yet.

Research and answer, separating what is a fact with a source from your own judgement:
1. What do independent repair shops need from a digital vehicle inspection app before they would use it daily? Cover technician, parts, service advisor and owner. Name what existing DVI products offer and which of it is essential versus nice to have.
2. What must the shop copy PDF contain for parts ordering and estimating? Say what the design is missing or should drop.
3. Which shop management systems do small US shops commonly use, and how do inspection results usually get into them?
4. What blocks a public App Store release of this app as built? Check at least: the Gemini API key shipped inside the app, sending walkaround video (faces, plates, voices) to a third-party AI and the consent and disclosure Apple and Google require, free versus paid API data use, privacy policy and privacy manifest, account and data deletion rules, and legal or liability wording on a report.

Then give a short ranked list: must have before a first real shop tries it, must have before public release, can wait. Cite official documentation or vendor URLs for factual claims, and if you cannot browse, say so and mark those claims unverified. Do not propose that the AI diagnose or price anything. No code. Under 900 words.
```

## [FOR VS CODE GEMINI] Shop copy PDF and share sheet UX review (model: Neon)

```
Act as a read-only UX reviewer. First read @GEMINI.md and follow its rules. Open and look at @docs/ui-review/pdf/sample.pdf; if you cannot see it, say so and stop. Then read @docs/superpowers/specs/2026-12-23-m2-shop-pdf-design.md, @MechView/Media/ShopPDFRenderer.swift and @MechView/Screens/SharePDFSheet.swift.

Readers of the PDF: a parts person ordering parts and whoever writes the estimate, often on a phone screen or printed. The writer: a mechanic on a shop floor with dirty hands. This is a proof of concept. The sample uses made-up data: repeated sentences and a gray box instead of a photo are placeholders.

Give findings ordered by impact: what a reader would miss or misread in the PDF, and what slows the mechanic on the share sheet, with one concrete fix each and a small text sketch where layout changes. Say what is fine as it is. Do not propose prices, labor hours, a customer copy or integrations. No code. Under 400 words.
```

## [FOR VS CODE GEMINI] Repair order, odometer, shop and technician setup (design research, model: Carbon)

```
Act as a read-only product and design researcher. First read @GEMINI.md and follow its rules. Then read @CLAUDE.md, @docs/ROADMAP.md, @docs/SPEC.md, @docs/superpowers/specs/2026-12-23-m2-shop-pdf-design.md and @MechView/Screens/SharePDFSheet.swift. Today MechView is a proof of concept: one iPhone, no backend, no login, shop software not known. A sheet shown when sharing a PDF asks for repair order number, odometer, shop name and technician name.

Answer each, giving what to do now in the proof of concept and what to do later:
1. Repair order number: how do digital vehicle inspection products and shop management systems get it onto an inspection? Does the technician type it, scan it, or is a job sent to the app and picked from a list? What must be true before jobs can be sent to the app?
2. Odometer: should the app fill it automatically when the mechanic says the mileage aloud, or when the dashboard shows it in the walkaround video? Compare the existing Gemini analysis pass with on-device Apple Vision text recognition (the app already reads VINs on the device this way). Say how errors are caught (trip meter, miles versus kilometers, misheard digits) and whether confirmation is required. The app must never invent a value.
3. Shop name: where should it be set and edited (first launch, a settings screen, the share sheet)?
4. Technician: should each technician have a profile in the app? Consider one phone per tech versus a shared shop phone, with no login now and accounts later. Say what to store now so accounts can be added without rework.

Cite official documentation or vendor URLs for factual claims, and if you cannot browse, say so and mark them unverified. Separate facts from your judgement. No code. Under 600 words.
```

## [FOR VS CODE GEMINI] Services the technician recommends aloud (model: Carbon)

```
Act as a read-only product and design researcher. First read @GEMINI.md and follow its rules. Then read @CLAUDE.md, @docs/ROADMAP.md, @docs/SPEC.md, @MechViewKit/Sources/MechViewKit/Prompts/DefaultSystemInstruction.swift, @MechViewKit/Sources/MechViewKit/Prompts/PromptBuilder.swift and @MechViewKit/Sources/MechViewKit/Models/ShopDocument.swift.

Planned feature (backlog, not being built yet): when the mechanic says aloud that a service is needed (oil change, brake fluid flush, and the like), it appears in its own "Services" section of the report and shop copy PDF, with no photo or arrow. The app never suggests a service from mileage or on its own, and never invents prices, labor hours or intervals.

Research and answer:
1. How do digital vehicle inspection products and shop management systems present recommended services compared with inspection findings? What statuses or urgency levels do they use (due now, due soon, overdue, declined, completed)?
2. What does parts or estimating need for each service (for example fluid type, capacity, mileage)? Which of those could the technician realistically say aloud, and which must never be filled in by the app?
3. When is something a service and when is it a defect finding? Give rules for unclear cases, such as leaking brake fluid plus "needs a flush", worn pads "needs a brake job", or "oil change is fine", so nothing is listed twice or lost.
4. What should the report and PDF section look like, and what should the technician be able to edit, add or remove by hand?
5. How should the existing analysis request and saved data change? Today each finding needs a timestamp and gets a still photo and a square. Cover older saved reports.
6. List test sentences a technician might say, including noisy or vague ones, with the expected result for each.
7. Which paid, free and open-source databases or APIs hold information useful for this (service names, fluid types and capacities, service-related parts, OEM maintenance schedules)? For each give coverage, cost, licence (including whether an app may store, show or redistribute the data) and how current it is. Such data may only inform the parts department; the app still never suggests a service itself.

Cite official documentation or vendor URLs for factual claims, and if you cannot browse, say so and mark them unverified. Separate facts from your judgement. End with a short recommended first version and what to leave for later. No code. Under 1000 words.
```

## [FOR VS CODE GEMINI] Part number lookup by VIN (model: Carbon)

```
Act as a read-only product and technical researcher. First read @GEMINI.md and follow its rules. Then read @CLAUDE.md, @docs/ROADMAP.md and @docs/SPEC.md. MechView is a proof of concept: one iPhone, no backend, no login, no third-party SDKs, shop software not known. Today the VIN is sent only to NHTSA.

Idea (backlog, not being built yet): for a repair the technician calls out, look up the OEM and aftermarket part numbers that fit that car by VIN and show them to the parts department. A person confirms before anything is ordered.

Research and answer:
1. Which data sources give part numbers and fitment by VIN in the US, for OEM and for aftermarket? For each: who can get access (a proof of concept by one developer, a shop, a software company), cost if published, API availability, licence limits on storing or showing results, and whether NHTSA or any free source offers part numbers at all.
2. How accurate is VIN-only fitment? When is more needed (engine, trim, production date, position, the part already on the car)?
3. Can parts be looked up through the parts-ordering or shop management tools shops already use, so the app only hands over the VIN and the part name? How does that handoff work?
4. The mechanic is the expert. What is the risk of naming a part from a photo alone, compared with only from what the technician said or typed?
5. What would have to change in this app (server, keys, sending the VIN to another company, privacy disclosure)?
6. Separately list paid, free and open-source databases or APIs for part numbers, fitment or vehicle data, including open datasets and public GitHub projects. For each give coverage, cost, licence (including commercial use and redistribution), how current and trustworthy it is, and whether it has real part numbers or only vehicle data.

Cite official documentation or vendor URLs for factual claims, and if you cannot browse, say so and mark them unverified. Separate facts from your judgement. End with a recommended cheapest first step for a proof of concept and what to leave for later. No code. Under 900 words.
```
