# Gemini Feedback

Paste Gemini's notes here (or into the chat). Claude verifies each point before changing `docs/SPEC.md`.

## Gate 2 — Prompt 1 research (VS Code Gemini, 2026-12-18)

_Raw answer, unedited. Not yet verified by Claude; see SPEC.md changes for what was accepted._

Read [GEMINI.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/GEMINI.md), [SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md), [ROADMAP.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/ROADMAP.md), and [CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md) (read-only; no files modified). Web search was available in this session; results below reflect current December 2026 official documentation.

---

## A. Models and thinking

### 1. Free-tier models supporting video + image + structured JSON + `box_2d`
- **Answer:** On the Google AI Studio / Gemini Developer API **free tier** (as of Dec 2026), confirmed active multimodal models supporting video input, image input, structured JSON output, and 2D bounding-box (`box_2d`) localization are:
  - `gemini-4-hydrogen` (GA; recommended default for M1 — free tier available; supports video, image, audio, structured output, spatial `box_2d`, agentic video understanding, and `fileSearch`/`googleSearch`).
  - `gemini-3.5-flash-lite` (GA; free tier available; lightweight/high-throughput fallback).
  - *Gemini 3 Flash variants* (`gemini-3.8-flash`, `gemini-3.6-flash`, `gemini-3-flash-preview`, `gemini-3.1-flash-lite`) are in the Gemini 3 lineup, though `gemini-3.8-flash` is being succeeded by `gemini-4-hydrogen` and free-tier availability varies per model — confirm live active IDs for your key via `GET https://generativelanguage.googleapis.com/v1beta/models`.
  - *Do not rely on Gemini 2.5 for a new project:* `gemini-2.5-flash` and `gemini-2.5-pro` are **deprecated**; `gemini-2.5-flash-lite` remains active only for **past active users** (restricted access).
  - `gemini-4-carbon`, `gemini-4-neon`, and `gemini-4-argon` are **paid tier only** (no free tier).
- **Docs:** https://ai.google.dev/gemini-api/docs/models · https://ai.google.dev/gemini-api/docs/pricing
- **Status:** **verified** (for `gemini-4-hydrogen`, `gemini-3.5-flash-lite`, `gemini-2.5-*` deprecation/restriction, and `gemini-4-carbon`/`neon`/`argon` paid-only; exact current free-tier eligibility of every `gemini-3.*` preview ID **could not verify** exhaustively from static pages — verify against `/v1beta/models` + AI Studio Rate Limits).

### 2. Does `gemini-4-hydrogen` exist? Status?
- **Answer:** **Yes.** `gemini-4-hydrogen` is **Gemini 4 Hydrogen**, released November 2026, status **Generally Available (GA)** / active production model. Unified 1,048,576-token context window, 65,536 default sync max output tokens (extendable via long decodes), native text/image/video/audio/document input, available on the **free tier** (paid: \$1.50/1M input, \$7.50/1M output incl. thinking tokens).
- **Docs:** https://ai.google.dev/gemini-api/docs/models · https://ai.google.dev/gemini-api/docs/pricing
- **Status:** **verified**

### 3. Thinking configuration (`thinkingLevel` vs `thinkingBudget`) & exact REST JSON
- **Answer:**
  - **Gemini 4 (`gemini-4-hydrogen`, etc.):** Use **`thinkingLevel` exclusively**. Valid values for `gemini-4-hydrogen` are `"low"`, `"medium"`, `"high"` *(default)*, and `"xhigh"`. Passing **`thinkingBudget`**, passing **both** `thinkingLevel` and `thinkingBudget`, or passing **`"minimal"`** to `gemini-4-hydrogen` returns **HTTP `400 INVALID_ARGUMENT`**.
  - **Important caveat for Gemini 4:** Custom `temperature`, `topP`, and `topK` are **ignored** by `gemini-4-hydrogen` when its reasoning config is active.
  - **Gemini 3.x:** Primarily uses `thinkingLevel` (some 3.x models support `"minimal"`, `"low"`, `"medium"`, `"high"`); maintains backwards compatibility for `thinkingBudget`, but never pass both together (`400 INVALID_ARGUMENT`).
  - **Gemini 2.5 (legacy):** Uses `thinkingBudget` (integer token cap; `-1` for dynamic).
  - Exact REST JSON under `generationConfig`:
    - Gemini 4 / Gemini 3: `"generationConfig": { "thinkingConfig": { "thinkingLevel": "low", "includeThoughts": false } }`
    - Gemini 2.5 (legacy): `"generationConfig": { "thinkingConfig": { "thinkingBudget": 2048, "includeThoughts": false } }`
- **Docs:** https://ai.google.dev/gemini-api/docs/thinking · https://ai.google.dev/api/generate-content
- **Status:** **verified**

---

## B. Video input

### 4. `videoMetadata.fps`: placement, valid range, default, restrictions
- **Answer:**
  - **Exact REST placement:** Direct sibling of `fileData` (or `inlineData`) inside a `Part` object (because `metadata` is a Proto3 `oneof` on `Part`, flattened in JSON — do **not** wrap in a `"metadata"` object in `generateContent` REST JSON):
    `{ "fileData": { "fileUri": "...", "mimeType": "video/mp4" }, "videoMetadata": { "fps": 1.0 } }`
    Optional sibling fields: `startOffset` / `endOffset` (duration strings like `"10.5s"`).
  - **Valid range:** `(0.0, 24.0]` (strictly > 0 up to 24.0; decimals like `0.5` or `2.0` supported).
  - **Default:** `1.0` FPS if omitted.
  - **Restrictions:** `videoMetadata.fps` controls **static video processing** (the default mode on `generateContent`). In **agentic video understanding** mode (opt-in on supported models, where the model runs a server-side Think–Act–Observe loop and dynamically zooms/samples frames), the model adaptively varies FPS rather than uniformly decoding at a single upfront static `fps`.
- **Docs:** https://ai.google.dev/api/caching · https://ai.google.dev/gemini-api/docs/video-understanding
- **Status:** **verified**

### 5. Timestamp format, sub-second accuracy (1 FPS vs 2 FPS), and prompting
- **Answer:**
  - **Documented format:** Official video docs specify **`MM:SS`** (e.g., `00:14`, `01:15`) when referring to moments in a video.
  - **Accuracy at 1 FPS vs 2 FPS:** Static mode natively anchors visual frames to the sampling rate (1-second granularity at default 1 FPS; 0.5-second frame cadence at 2 FPS), and docs note millisecond-level precision is not native out-of-the-box in static mode. No official Google benchmark quantifies exact sub-second error at 1 FPS vs 2 FPS.
  - **Prompting for `"seconds from start"`:** Google docs do **not** publish a special recipe for decimal `timestamp_seconds`; because Gemini's native timestamp convention is `MM:SS`, either (a) have the schema/prompt request `timestamp_mm_ss` (`"MM:SS"`) and parse to seconds client-side, or (b) keep `timestamp_seconds` and validate empirically on your 4-clip matrix against `MM:SS` (expect ~±1 s drift at 1 FPS, which your `t+1s` / `t-1s` fallback in [SPEC.md §6.4](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L92) already anticipates).
- **Docs:** https://ai.google.dev/gemini-api/docs/video-understanding
- **Status:** **verified** for `MM:SS` format and 1 FPS native granularity; **could not verify** official 1 FPS vs 2 FPS sub-second accuracy numbers or an official `"seconds from start"` prompting recipe (not documented).

### 6. `mediaResolution` for video & token costs per second
- **Answer:**
  - **Yes**, `generationConfig.mediaResolution` exists (enum: `MEDIA_RESOLUTION_UNSPECIFIED`, `MEDIA_RESOLUTION_LOW`, `MEDIA_RESOLUTION_MEDIUM`, `MEDIA_RESOLUTION_HIGH`, plus per-part resolution options on Gemini 3/4).
  - **Video token costs (at 1 FPS static):**
    - **Note on doc differences across generations:**
      - On **Gemini 3 / Gemini 4 (`media-resolution` doc):** `LOW` and `MEDIUM` are treated **identically for video** at **~70 tokens/frame** (~100 tokens/sec incl. audio/metadata); `HIGH` is **~280 tokens/frame** (~300 tokens/sec incl. audio).
      - On **legacy/default static docs (`video-understanding` doc):** default/standard resolution is cited as **~258 tokens/frame** + **~25–32 tokens/sec audio** ≈ **~300 tokens/sec** (and low resolution **~66 tokens/frame** + ~32 audio ≈ **~100 tokens/sec**).
    - Scaling FPS to `2.0` roughly doubles the visual frame tokens per second (audio stays fixed at ~25–32 tokens/sec).
- **Docs:** https://ai.google.dev/gemini-api/docs/media-resolution · https://ai.google.dev/gemini-api/docs/video-understanding
- **Status:** **verified**

### 7. Prompt part ordering rules (single video vs single image)
- **Answer:**
  - **Single video:** **Verified — place the text prompt *after* the video part** (`[videoPart, textPart]`). Matches [SPEC.md §6.2](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L84).
  - **Single image:** **Docs conflict / are inconsistent.** General multimodal best-practice guidance on `ai.google.dev` (and Vertex AI) recommends placing a single media item **before** the text prompt (`[imagePart, textPart]`), whereas several `ai.google.dev` SDK/cookbook examples (including the bounding-box example) pass `[prompt, image]`. Gemini accepts both orders; treating `[text, image]` as a strict requirement in [SPEC.md §6.4](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L90) and [CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md#L41) is not universally mandated by official docs.
- **Docs:** https://ai.google.dev/gemini-api/docs/video-understanding · https://ai.google.dev/gemini-api/docs/image-understanding
- **Status:** **verified** (video after-part rule confirmed; image order explicitly noted as inconsistent across Google docs).

---

## C. Files API

### 8. Exact REST resumable upload sequence, URI extraction, and `ACTIVE` polling
- **Answer:**
  1. **Start resumable session:** `POST https://generativelanguage.googleapis.com/upload/v1beta/files?key=$GEMINI_API_KEY` (or `X-Goog-Api-Key` header)
     - Headers:
       - `X-Goog-Upload-Protocol: resumable`
       - `X-Goog-Upload-Command: start`
       - `X-Goog-Upload-Header-Content-Length: <byte_count>`
       - `X-Goog-Upload-Header-Content-Type: video/mp4`
       - `Content-Type: application/json`
     - Body: `{"file": {"display_name": "inspection.mp4"}}`
     - Read the response header **`X-Goog-Upload-URL`** (case-insensitive in HTTP/2).
  2. **Upload & finalize:** `POST` (or `PUT`) to `<upload_url>`
     - Headers:
       - `Content-Length: <byte_count>`
       - `X-Goog-Upload-Offset: 0`
       - `X-Goog-Upload-Command: upload, finalize`
     - Body: raw `.mp4` bytes.
     - Response JSON wraps the file object: `{"file": { "name": "files/<id>", "uri": "https://generativelanguage.googleapis.com/v1beta/files/<id>", "state": "PROCESSING" | "ACTIVE" | "FAILED", ... }}`. Read `file.uri` (for `fileData.fileUri`) and `file.name` (for polling).
  3. **Poll until `ACTIVE`:** `GET https://generativelanguage.googleapis.com/v1beta/{name}?key=$GEMINI_API_KEY` (where `{name}` is e.g. `files/a1b2c3...`, i.e., `/v1beta/files/<id>`).
     - **Important REST shape difference:** `files.get` returns the `File` resource at the **top level** (`{ "name": "...", "uri": "...", "state": "ACTIVE", "error": ... }`) — **not** wrapped in `{"file": ...}`. Poll while `state == "PROCESSING"`; abort on `state == "FAILED"` (read `error`); proceed when `state == "ACTIVE"`.
- **Docs:** https://ai.google.dev/gemini-api/docs/files · https://ai.google.dev/api/files
- **Status:** **verified**

### 9. Files API retention and storage limits (free tier)
- **Answer:**
  - **Retention:** Confirmed **48 hours** (automatically deleted after 48 h; cannot be extended). Your 47 h staleness rule in [SPEC.md §5.2](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L75) is sound.
  - **Max file size (free tier):** **2 GB** per file (paid tier docs also reference up to 20 GB on newer tiers/GCS registration, but standard Files API free tier is 2 GB/file).
  - **Total project storage:** **20 GB** per project.
- **Docs:** https://ai.google.dev/gemini-api/docs/files · https://ai.google.dev/api/files
- **Status:** **verified**

### 10. When Files API is required vs `inlineData` (20 MB limit)
- **Answer:** Use the Files API whenever the **total HTTP request size** (including base64-encoded media + prompt text; remember base64 adds ~33% overhead) exceeds **20 MB**, OR whenever you want to reuse the same media across multiple `generateContent` calls (like your Prompt Playground reruns). Always using Files API for video as planned in [SPEC.md §6.1](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L81) is the exact documented best practice.
- **Docs:** https://ai.google.dev/gemini-api/docs/video-understanding · https://ai.google.dev/gemini-api/docs/files
- **Status:** **verified**

---

## D. Structured output and `box_2d`

### 11. `responseMimeType` + `responseSchema` vs `responseJsonSchema`, and supported subset
- **Answer:**
  - Both `responseSchema` and `responseJsonSchema` are live in `generationConfig` alongside `"responseMimeType": "application/json"` (**never pass both** in the same request).
  - **`responseJsonSchema` is the newer, current standard** for REST/JSON Schema: accepts standard JSON Schema (lowercase types, `type: ["string", "null"]` for nullable, `anyOf`, `$ref`/`$defs`, `additionalProperties`, `minimum`/`maximum`, `prefixItems`).
  - **`responseSchema`** uses the older OpenAPI 3.0 subset (uppercase types like `"OBJECT"`, `"STRING"`, `"ARRAY"`, `nullable: true`).
  - **Supported keywords (enforced):** `enum`, `nullable` / `type: ["string", "null"]`, arrays (`type: "array"`, `items`), `minItems` / `maxItems`, `required`, `minimum` / `maximum`, `anyOf`, `$ref`.
  - **Not enforced (ignored):** `minLength`, `maxLength`, `uniqueItems`, `contains`. Overly complex/deep schemas or large enums can trigger `400 INVALID_ARGUMENT` (grammar complexity limit).
- **Docs:** https://ai.google.dev/gemini-api/docs/structured-output · https://ai.google.dev/api/generate-content
- **Status:** **verified**

### 12. `box_2d` convention, structured JSON compatibility, prompting, and "not found"
- **Answer:**
  - **Convention:** Confirmed — 4 integers normalized **0–1000** in **`[ymin, xmin, ymax, xmax]`** order, origin `(0, 0)` at top-left. Pixel conversion: `x = (xmin / 1000.0) * width`, `y = (ymin / 1000.0) * height`.
  - **Works with structured JSON output?** **Yes** — official `ai.google.dev` examples explicitly combine `box_2d` detection with `responseMimeType: "application/json"` + schema.
  - **Recommended prompt wording:** Official docs use direct phrasing naming the exact coordinate contract:
    `"Locate <component> (<visual_target_hint>) in this image. Return box_2d as [ymin, xmin, ymax, xmax] integers normalized to 0-1000."`
  - **Signalling "not found":** Google docs do **not** define a built-in `not_found` convention for `box_2d`. Your Pass 2 schema (`{"found": bool, "box_2d": [int] | null, "label": string}` — make `box_2d` nullable or empty array when `found == false` so the schema doesn't force fabricated coordinates!) plus client-side bounds validation (`0...1000`, `ymin < ymax`, `xmin < xmax`) is the right pattern.
- **Docs:** https://ai.google.dev/gemini-api/docs/image-understanding
- **Status:** **verified** for `box_2d` format, 0–1000 scale, structured-output compatibility, and prompt style; **could not verify** an official Google-prescribed "not found" schema convention (none documented).

### 13. Image input: max inline size, recommended resolution, token cost of ~1600 px JPEG
- **Answer:**
  - **Max inline size:** Subject to the **20 MB total request size** limit (base64 + prompt). A single 1600 px JPEG (~0.2–0.6 MB) easily fits inline.
  - **Token cost (depends on model generation & `mediaResolution`):**
    - **Gemini 3 / Gemini 4 (`mediaResolution`):** Token budget is driven by `mediaResolution` rather than fixed 768 px tiles: `low` = **280 tokens**, `medium` = **560 tokens**, `high` = **1,120 tokens**, `ultra_high` = **1,600+ tokens** per image. For single-frame `box_2d` localization of small car parts, `high` (1,120 tokens) is recommended.
    - **Legacy 2.5 tiling rule:** If both sides ≤ 384 px → **258 tokens**; larger images are scaled/cropped into **768×768 tiles** at **258 tokens/tile**. For a ~1600×900 (or 900×1600) JPEG → `ceil(1600/768) × ceil(900/768) = 3 × 2` (or `2 × 2` if downscaled to fit) → roughly **1,032–1,548 tokens**.
  - **Recommended resolution:** Capping long edge at ≤ 1600 px JPEG ~0.85 ([SPEC.md §6.3](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L87)) is well-suited for `box_2d` detail without excessive payload size.
- **Docs:** https://ai.google.dev/gemini-api/docs/image-understanding · https://ai.google.dev/gemini-api/docs/media-resolution
- **Status:** **verified**

---

## E. Free tier

### 14. Current free-tier rate limits (RPM, TPM, RPD)
- **Answer:** Google **no longer publishes a fixed global static table** of exact numeric RPM, TPM, and RPD values per model in `ai.google.dev` docs. Quotas are dynamic, enforced **per Google Cloud project** (not per API key — multiple keys in one project share quota), reset daily at midnight Pacific Time, and exceeding any single dimension returns `429 RESOURCE_EXHAUSTED`. You must check your project's live numeric RPM/TPM/RPD directly in **Google AI Studio → Rate Limits** (`https://aistudio.google.com/`).
- **Docs:** https://ai.google.dev/gemini-api/docs/rate-limits
- **Status:** **could not verify** exact static numeric RPM/TPM/RPD values (intentionally omitted from official public docs; must be read from AI Studio dashboard for your project).

### 15. Free-tier vs paid-tier data-use terms
- **Answer:**
  - **Free Tier (Unpaid Services):** Google **may use** prompts, uploaded videos/images, and outputs to provide, improve, and train Google products/models, and **human reviewers** may read, annotate, and process that data. Google explicitly instructs developers not to submit sensitive, confidential, or personal customer data on the free tier. *(Regional exception: EEA, UK, and Switzerland follow paid-tier data protections even on unpaid quota.)*
  - **Paid Tier (Pay-as-you-go with linked Cloud Billing):** Google states it **does not use** your prompts, media, or responses to train/improve models, and data is **not** routed to human reviewers for model training.
  - **Migration impact (M1 → M3):** Switching is a billing/project config change (linking Cloud Billing to your AI Studio/GCP project or swapping API key/project), matching your M3 seam — but **never run real customer vehicles (plates, VINs, customer voices) on the M1 free-tier key**.
- **Docs:** https://ai.google.dev/gemini-api/terms
- **Status:** **verified**

---

## F. Apple side (iOS 18+)

### 16. `AVAssetImageGenerator` async APIs & portrait frame-extraction recipe
- **Answer:**
  - `func image(at time: CMTime) async throws -> (image: CGImage, actualTime: CMTime)` and `func images(for times: [CMTime]) -> AVAssetImageGenerator.Images` are both available since **iOS 16.0+** (and macOS 13.0+), so fully available on iOS 18+.
  - Setting `requestedTimeToleranceBefore = .zero`, `requestedTimeToleranceAfter = .zero` (default is `.positiveInfinity`, which snaps to keyframes), and `appliesPreferredTrackTransform = true` (default is `false`, which yields unrotated landscape sensor frames for portrait iPhone videos) is confirmed as the exact documented recipe for frame-accurate, correctly oriented `CGImage` frames.
- **Docs:** https://developer.apple.com/documentation/avfoundation/avassetimagegenerator/image(at:) · https://developer.apple.com/documentation/avfoundation/avassetimagegenerator/images(for:) · https://developer.apple.com/documentation/avfoundation/avassetimagegenerator
- **Status:** **verified**

### 17. `AVAssetExportPreset1280x720` portrait orientation & iOS 18 pitfalls
- **Answer:**
  - **iOS 18 API deprecation:** `AVAssetExportSession.exportAsynchronously(completionHandler:)` is **deprecated in iOS 18**. Use `try await exportSession.export(to: outputURL, as: .mp4)` (and `exportSession.states(updateInterval:)` for progress).
  - **Portrait orientation pitfall:** Apple's `AVAssetExportPreset1280x720` doc describes it strictly as *"a preset to export a 1280 by 720 movie (720p HD) that contains H.264 video and AAC audio"* and does **not** explicitly guarantee 720×1280 upright pixel baking for portrait sources. In practice, iPhone portrait `.mov` clips store landscape sensor pixels + a 90° `preferredTransform` matrix; exporting with `AVAssetExportPreset1280x720` can either preserve rotation only as MP4 track metadata (leaving raw pixels 1280×720, which breaks if a downstream video pipeline ignores the MP4 rotation matrix) or export sideways if an `AVVideoComposition` is introduced without explicitly swapping `renderSize` to `(720, 1280)` and applying `preferredTransform` via `AVMutableVideoCompositionLayerInstruction`. Test Clip #1 must verify the exported `compressed.mp4` dimensions, `preferredTransform`, **and** how Gemini perceives upright vs rotated frames.
- **Docs:** https://developer.apple.com/documentation/avfoundation/avassetexportpreset1280x720 · https://developer.apple.com/documentation/avfoundation/avassetexportsession/export(to:as:) · https://developer.apple.com/documentation/avfoundation/avassetexportsession/exportasynchronously(completionhandler:)
- **Status:** **verified** for iOS 18 `export(to:as:)` deprecation/replacement; **could not verify** an official Apple doc guarantee that `AVAssetExportPreset1280x720` preserves portrait display size without `AVVideoComposition` (Apple's doc page is silent on portrait transform behavior — verify on-device).

---

## G. Shop-floor sanity check (advisory only)

Compared against ASE Motorist Assurance Program (MAP) / AutoVitals / AAA / standard shop DVI conventions (sources: `motorist.org`, `autovitals.com`, AAA tire safety guidelines):

1. **Brake pads (yours: Green > 5 mm, Yellow 3–5 mm, Red < 3 mm):**
   - **Flag — `3 mm` boundary:** Industry DVI / MAP standards widely classify **3 mm (≈ 3/32") and below as RED** (mandatory replacement; mechanical wear indicators / "squealers" engage around 3 mm and thermal capacity drops), with **4–5 mm as Yellow** and **6 mm+ as Green**. Under your rule (`red < 3 mm`), a mechanic saying *"pads are at 3 mil"* lands in Yellow instead of Red unless the mechanic explicitly calls it urgent.
2. **Tire tread (yours: Green > 5/32", Yellow 3/32"–5/32", Red < 3/32"):**
   - **Mostly aligned, minor wet-weather nuance:** Putting `< 3/32"` (i.e., 2/32" and under) as **Red** matches the U.S. legal minimum / tread-wear-bar threshold, and **6/32"+** as Green matches industry convention. Note that **AAA and many shops treat 4/32" as the wet-weather replacement threshold** (still typically Yellow in DVI, with 3/32"–4/32" strongly cautioned), so your Yellow range (`3/32"–5/32"`) is standard, though some shops start Red at `3/32"` in winter/rainy climates.
3. **Battery voltage (yours: Green > 12.4 V, Yellow 12.0–12.4 V, Red < 12.0 V):**
   - **Major flag — resting vs. running / surface charge / AGM:**
     - **Running/charging voltage (~13.7–14.7 V):** If a mechanic tests voltage with the engine running (checking alternator output) or reads a battery with surface charge right after shutoff, **> 12.4 V will falsely score Green** even on a weak battery (and conversely, 13.0 V running indicates a failing alternator, not a healthy battery!).
     - **Resting (engine-off, no surface charge) open-circuit voltage:** Standard flooded lead-acid is **12.6–12.8 V at 100%**, **12.4 V at ~75%**, **12.2 V at ~50%** (sulfation starts), **12.0 V at ~25%**, **≤ 11.9 V discharged**. AGM batteries rest slightly higher (**12.8–13.0 V** at 100%). Calling 12.5 V "Green" is slightly lenient for AGM, and 12.1–12.2 V is already marginal/needs charge + load test.
     - **Cranking voltage:** A mechanic may also narrate cranking voltage (healthy ≥ ~9.6 V), which would falsely score **Red** under `< 12.0 V`.
   - **Advisory tweak for [SPEC.md §8](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L136):** Clarify in the prompt that battery voltage thresholds apply **only to resting (engine-off) open-circuit voltage**, and not to running/alternator voltage (~13.7–14.7 V) or cranking voltage (~9.6 V+ under load).

---

## H. Tools hook (M4 seam)

### 18. `generateContent` REST `tools` array for `file_search` and `google_search`
- **Answer:**
  - **Exact `generateContent` REST JSON shapes** (note **camelCase** in `generateContent` REST JSON; snake_case `file_search` / `file_search_store_names` is Python SDK / Interactions API):
    - **File Search:**
      ```json
      "tools": [{ "fileSearch": { "fileSearchStoreNames": ["fileSearchStores/<store-id>"] } }]
      ```
    - **Google Search grounding:**
      ```json
      "tools": [{ "googleSearch": {} }]
      ```
  - **Supported models:** Both `fileSearch` and `googleSearch` are supported on **Gemini 4** (`gemini-4-hydrogen`, `gemini-4-neon`, `gemini-4-carbon`, `gemini-4-argon`), **Gemini 3** (`gemini-3.8-flash`, `gemini-3.6-flash`, `gemini-3.5-flash-lite`, `gemini-3.1-pro-preview`, `gemini-3.1-flash-lite`, `gemini-3-flash-preview`), and legacy `gemini-2.5-flash-lite`.
  - **Combining with video input + structured JSON output:**
    - **Video + tools:** Supported.
    - **Structured JSON (`responseMimeType: "application/json"` + schema) + `fileSearch` / `googleSearch`:** Supported on **Gemini 3 and Gemini 4** models (use `responseJsonSchema`). *(Caveat: docs/issue reports note occasional empty responses or missing grounding metadata when combining `fileSearch` + structured JSON + `thinkingConfig` on some preview models — test before M4 rollout.)*
  - **Restrictions to respect when designing the M1 `tools` hook:**
    1. **Mutual exclusion:** `fileSearch` **cannot** be combined with `googleSearch` (or `urlContext`) in the same request.
    2. **Omit when empty:** Keep your plan in [SPEC.md §5.1](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L56) to omit `"tools"` entirely when empty (don't encode `"tools": []`).
    3. **Separate billing/quota:** `googleSearch` grounding has separate free-request limits/pricing beyond token quotas.
- **Docs:** https://ai.google.dev/gemini-api/docs/file-search · https://ai.google.dev/gemini-api/docs/google-search · https://ai.google.dev/gemini-api/docs/structured-output
- **Status:** **verified**

---

## Things that would break my plan

1. **Passing `thinkingLevel: "minimal"` or `thinkingBudget` to `gemini-4-hydrogen` → HTTP `400 INVALID_ARGUMENT` ([SPEC.md §6.2](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L84)).** `gemini-4-hydrogen` accepts only `"low"`, `"medium"`, `"high"`, `"xhigh"` — omit `"minimal"` from its Playground options and never encode `thinkingBudget` for Gemini 4.
2. **Expecting low `temperature` to work on `gemini-4-hydrogen` ([SPEC.md §6.2](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L84), [§10](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L158)).** Custom `temperature` (and `topP`/`topK`) is **ignored** on `gemini-4-hydrogen` under reasoning; don't rely on `temperature: 0.1` for determinism, and note/disable it in Playground for Gemini 4.
3. **Legacy 2.5 fallback assumptions.** `gemini-2.5-flash` and `gemini-2.5-pro` are deprecated, and `gemini-2.5-flash-lite` is restricted to prior active users — use `gemini-4-hydrogen` (default) and `gemini-3.5-flash-lite` (fallback) for a new AI Studio project.
4. **Files API JSON envelope mismatch between upload finalize and `files.get` polling ([SPEC.md §6.1](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L81)).** Upload finalize returns `{"file": { ... }}`, while `GET /v1beta/files/<id>` returns the `File` object at the **top level** without the `"file"` wrapper — using one `Decodable` type for both will break polling.
5. **Pass 2 schema forcing `box_2d` when `found == false` ([SPEC.md §7.2](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L121)).** Make `box_2d` nullable (`["array", "null"]` under `responseJsonSchema`) when `found == false`, otherwise constrained decoding forces the model to invent 4 integers.
6. **Hardcoded concurrency cap of 3 on free tier ([SPEC.md §6.5](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L95)).** Free-tier RPM/RPD limits are dynamic per project in AI Studio (not published statically); make Pass 2 concurrency configurable (e.g. default 2–3, adjustable in Playground) and handle `429` with backoff.
7. **`AVAssetExportSession` iOS 18 deprecation & portrait orientation ([SPEC.md §6.3](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L87), [CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md#L38)).** `exportAsynchronously` is deprecated on iOS 18 (use `try await export(to:as:)`), and `AVAssetExportPreset1280x720` does not have an official Apple doc guarantee that portrait pixels are baked upright — verify `compressed.mp4` orientation on-device (or bake with `AVVideoComposition` swapping `renderSize` to 720×1280 + `preferredTransform`).
8. **Pass 2 part order hard rule ([SPEC.md §6.4](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L90), [CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md#L41)).** Google docs are inconsistent on single-image part order (general multimodal guidance recommends `[image, text]`, while some SDK examples use `[text, image]`). Don't assume `[text, image]` is strictly required by the API — verify accuracy empirically.
9. **M4 `tools` hook allowing `fileSearch` + `googleSearch` together ([SPEC.md §5.1](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L56)).** Combining `fileSearch` and `googleSearch` in the same request is rejected by the API, and `generateContent` REST expects camelCase (`fileSearch`/`fileSearchStoreNames`, `googleSearch`), not snake_case.
10. **Battery voltage rule lacking engine-off qualifier ([SPEC.md §8](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L136)).** Without specifying *resting (engine-off) open-circuit voltage*, alternator charging readings (~14.2 V) will silently pass as Green and cranking voltage (~10 V) will falsely trigger Red.

## Gate 2 — Prompt 2 spec review (VS Code Gemini, 2026-12-18)

_Raw answer, unedited. Adopted/deferred items are listed in SPEC.md section 13._

Read-only review of [SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md), [ROADMAP.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/ROADMAP.md), and [CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md). Claims about Gemini API behavior are marked **unverified**.

### Must-Fix

1. **Pipeline resumability & data loss ([SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md) §5.2, §7.1, §10):**
   - Playground reruns change prompt/model/`fps`, yet §5.2 never invalidates `pass1.json`/`frames/`/`pass2/`/`annotated/`; `f1`/`f2` IDs will collide with stale prior files.
   - Write via temp file + atomic rename before advancing `state.json` to prevent truncated-file resumes.
   - Persist the Files API URI immediately post-upload *before* `ACTIVE` polling to avoid re-upload after mid-poll crashes.
   - Copy `PhotosPicker`'s temp file atomically inside the callback, preserving `.mov`/`.mp4` extension instead of hardcoding `original.mov`.
   - Sanitize or client-assign `finding.id` before using `frames/<findingId>.jpg` (model IDs risk collisions or path traversal).

2. **Swift 6 strict-concurrency risks ([SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md) §5, §5.2, §6.5, §10):**
   - `AVAsset`, `AVAssetImageGenerator`, `AVAssetExportSession`, and `UserDefaults` are non-`Sendable`; pass `URL` and `Sendable` config snapshots across isolation boundaries.
   - Require `: Sendable` on `GeminiClient`, `InspectionStore`, and `ReportRenderer`; stream `Sendable` state snapshots to `@MainActor @Observable` view models and keep rendering off `@MainActor`.
   - Guard `ReportPipeline` reentrancy per run UUID (concurrent Retry/Playground `await`s can double-upload); fold mutable `UploadCache` into `InspectionStore` (`state.json` single source of truth).

3. **Arrow-placement edge cases ([SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md) §9):**
   - Boxes >60% point to **box center**, covering the defect (§2 anti-goal); stop at perimeter or draw border-only.
   - Tight <60% boxes (e.g., 85%×70%) can fail all 4 sides' min-tail checks with no fallback.
   - Step 2 offsets the tip without clamping it inside the image; edge/corner boxes clip tips/strokes (add edge inset, clamp tip, define tie-breaks for portrait/landscape symmetry, and document top-left UIKit origin `ymin=0`).

4. **Pass 1 prompt conflicts & omissions ([SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md) §8 vs §7.1, §1–2):**
   - "or clearly shows" invites visual hallucination (§1–2); restrict to narrated findings.
   - §8 omits `id`, `measured_value` (`null` if unspoken), and `dtc_codes` (`[]`) required by §7.1.
   - "threshold… when one exists" invites invented external thresholds; restrict to the 3 listed rules, define unlisted-item/alternate-unit handling, and clarify mechanic judgment vs red-override priority.
   - Model-side sorting breaks `FindingSorter`'s video-order tie-break; request chronological order and the clearest *visual* timestamp (pointed at, not merely named).

5. **Cross-doc contradictions ([CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md), [SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md), [ROADMAP.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/ROADMAP.md)):**
   - [CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md#L21) names `GeminiVideoService` vs `GeminiClient` (§5.1); [ROADMAP.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/ROADMAP.md#L7) cites "Gemini Web" vs [CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md#L13) ("No separate web chat").
   - §5.2 omits `AVAssetExportPreset1280x720`, portrait-orientation verification ([CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md#L38)), and the 30 s–3 min duration limit ([CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md#L3)).

### Suggestions

6. **Pass 2 retry & drift fallback ([SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md) §5.2, §6.4):** Skip completed `pass2/<id>.json` on retry. Sequential `t, t+1s, t-1s` misses blurry `found==true` frames, duplicates clamped edge timestamps, and triples API calls. Prefer local sharpness selection in `[t-1s, t+1s]` (CoreImage/vImage) or one 3-frame call returning `best_frame` + `box_2d` (multi-image `box_2d` accuracy **unverified**).

7. **Testing gaps ([SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md) §12):** Add tests for portrait/90°/180°/270° survival through `AVAssetExportPreset1280x720`, `{"findings": []}`, invalid `box_2d`, Playground invalidation, 429/concurrency-cap, and key redaction (§11). Add a 5th zero-defect + low-light clip to the 4-clip matrix to test hallucination resistance.

8. **M2–M4 seams ([SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md) §5.1–5.2, §7.1; [ROADMAP.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/ROADMAP.md)):**
   - **M2:** Wrap findings in a versioned `InspectionReport` (`schemaVersion`, run metadata) so VIN/recalls/PDF extend `ReportRenderer` without mutating `pass1.json`.
   - **M3:** Abstract `GeminiClient` auth as a header/token provider (for future backend proxy/Bearer auth) and keep file paths inside `InspectionStore`.
   - **M4:** Return raw response JSON alongside text from `GeminiClient` (already needed by Playground §10) so M4 reads `groundingMetadata` (**unverified**) without refactoring.


## Gate 3 — Prompt 3 plan review (VS Code Gemini, Carbon, 2026-12-18)

_Raw answer, unedited. Adopted/rejected items are summarized in the plan's Review Focus and task notes._

Review of [2026-12-18-mechview-m1.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/superpowers/plans/2026-12-18-mechview-m1.md) ("Plan") vs [SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md) and [CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md).

### Must-Fix

- **[1 Spec / 2 Interfaces] Tasks 8, 9, 11 (Plan L198, L226–234, L263; SPEC §2, §5.2, §6.4):** `.framesExtracted` conflicts with lazy extraction and `t±1 s` fallback in `runPass2`; unless `r<N>/frames/<id>.jpg` stores the `usedTimestamp` JPEG, `Annotating` draws `t±1`'s box onto frame `t`.
- **[1 Spec / 2 Interfaces / 3 macOS] Tasks 8–10, 13 (Plan L200–202, L231, L248, L290; SPEC §5.2 L89):** `MechViewKit` cannot import `AVFoundation`, leaving `RunState.durationSeconds` `nil` (never set), disabling Pass 1 upper-bound clamping and leaving `importCheck` (`<1 s` / `>3 min`) unwired.
- **[1 Spec / 2 Interfaces / 3 Tests] Tasks 7–9, 11, 14 (Plan L180, L201, L231, L263, L298–300; SPEC §5.1, §10, §12 L198):** Nothing stores request headers or timings for Playground; `x-goog-api-key` is header-only, so redacting `PromptBuilder` JSON cannot fail (test header/URL redaction in `MechViewKit`).
- **[1 Spec / 2 Interfaces] Tasks 8, 11, 13 (Plan L198–204, L263, L290; SPEC §5.1 L61, §5.2 L66/L90, §10 L189):** `RunFile` lacks `.report(Int)` (and `rerunPass1` must run through render); `.failed` drops which stage failed; `RunState` lacks `findingCount`/`worstSeverity` for Home; `ReportRenderer` seam is missing.
- **[4 Swift 6] Tasks 7–11, 14 (Plan L176–181, L202–203, L235–238, L246–252, L263, L296–298):**
  - *Actors:* Mark `FileInspectionStore.url(for:run:)` `nonisolated`; register active `ReportPipeline` tasks before the first `await` across `start`/`rerunPass1`.
  - *Sendable/closures:* Mark `GeminiFile.State: Sendable` and `sleep: @escaping @Sendable = { try await Task.sleep(for: $0) }`; don't capture non-`Sendable` `AVAssetImageGenerator` in Task 10's spy.
  - *AsyncStream:* Single-consumer stream breaks across `HomeViewModel` + `RunViewModel`; multicast continuations with `onTermination`.
  - *Pass 2 limiter/dedup:* Use a sliding-window `TaskGroup`, not a semaphore (`DispatchSemaphore` unavailable/deadlocks; custom semaphores leak on cancel); coalesce in-flight frame `Task`s in an actor.
  - *UserDefaults:* Non-`Sendable`; mark `PlaygroundViewModel` `@MainActor @Observable`.
- **[8 Gemini API] Tasks 6, 7, 14 (Plan L154–168, L180–191, L300):**
  - Encode `mediaResolution` as `MEDIA_RESOLUTION_LOW`/`_MEDIUM`/`_HIGH` (https://ai.google.dev/api/generate-content), not raw `String`.
  - `gemini-4-hydrogen` (`low|medium|high|xhigh`, confirmed free/paid) differs from fallback `gemini-3.5-flash-lite` (`minimal|low|medium|high`, no `xhigh`, `temperature` unsupported/ignored; https://ai.google.dev/gemini-api/docs/models); update `ThinkingLevel`/`validate()` (reject `.level` on `2.5`) and Task 14.
  - Skip `thought == true` parts (https://ai.google.dev/gemini-api/docs/thinking); test Step 2 upload headers, omit `x-goog-api-key` on `X-Goog-Upload-URL`, test `/v1beta/{file.name}` vs `/v1beta/models/{model}:generateContent` paths (https://ai.google.dev/api/files), and align "3 attempts" vs SPEC §6.5 "max 3" retries (`Retry-After` on 429).
- **[6 Ordering] Tasks 5, 15 (Plan L137–143, L303–308; CLAUDE.md L47):** Don't let agents read external home-directory secrets or run `grep -r` (scans gitignored files); have owner create the gitignored xcconfig, use `git grep`, wire `#include?` + `GENERATE_INFOPLIST_FILE` in Task 5 (avoids synced `Info.plist` collision), and run a live smoke test after Task 7/11.

### Suggestions

- **[3 Tests / 1 Spec] Tasks 1, 3, 5, 8, 10, 12, 13:** Drop unfalsifiable `extraKeysIgnored` (Task 1 L83); custom-decode `Pass2Result.box2d` so non-ints yield `nil` (Task 3 L110; SPEC §7.2); run `xcodebuild test` in Task 5 L143; pre-populate destination in `writesAreAtomic` (Task 8 L209); test ≤1600 px downscale and clamped frame identity/`NaN` in Task 10 L246–253 (generator clamps silently); set `format.scale = 1` (Task 12 L282); `ViewModelTests` cannot test card layout (Task 13 L292).
- **[5 Steps / 6 Ordering] Tasks 5, 9–13:** Split oversized Tasks 9, 10, 13; move `SecretsLoader`, `importCheck`, and Task 11 before simulator tests; avoid mid-step doc edits (Tasks 5, 11); clarify `pass1.json` format, `Double` "same second" bucketing, retrying 500-failed `pass2/<id>.json`, and SPEC §2/§10 camera optionality.
- **[7 Review Focus] Tasks 8–13 (Plan L24–30):** Keep #2 and #3; replace `NaN`/same-second/schema-blocked counts with likelier failures: (1) screen-lock dropping `URLSession` mid-upload/Pass-1; (2) 90°-rotated/HDR-shifted portrait frames; (3) speech-to-camera lag + fallback frame mismatch; (4) hallucinations or resting-voltage rules applied to running engines; (5) double-copied 4K originals filling disk.
- **[8 Gemini API] Tasks 6, 7:** Confirmed: `videoMetadata.fps` + part order (https://ai.google.dev/gemini-api/docs/video-understanding), `responseJsonSchema`, Files API envelopes/48 h expiry. **Unverified:** REST `fps <= 24` cap, Hydrogen ignoring `temperature`, `X-Goog-Upload-URL` accepting `x-goog-api-key`.
## Pause A — Prompt 4 review of Tasks 1-5 (VS Code Gemini, Neon, 2026-12-18)

_Raw answer, unedited._

### Must-Fix (Bugs & Spec Violations)

1. **`Pass2Result.validBox` ignores `found == false` (SPEC §7.2)** — [Pass2Result.swift:19-21](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/Pass2Result.swift#L19-L21)
   - If the model returns `{"found": false, "box_2d": [100,200,300,400]}`, `validBox` still returns a box. Guard `found` first: `guard found else { return nil }`.
   - Conversely, when `found == true` with an invalid/non-int `box_2d`, `found` remains `true` ([Pass2Result.swift:31-32](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/Pass2Result.swift#L31-L32)); normalize `found` on decode or enforce `validBox` as the sole presence check so callers don't skip SPEC §6.4/§7.2 fallback.

2. **`ArrowGeometry.callout` traps on `NaN`/infinite `imageSize` and breaks sort invariants on `NaN` `box`** — [ArrowGeometry.swift:68-85](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Geometry/ArrowGeometry.swift#L68-L85)
   - `min(1000, .nan)` evaluates to `1000`, and `(.infinity, .infinity)` yields `imageSize.width - inset == .nan`, trapping in `ClosedRange` at lines 75–76. `NaN` box coordinates also break `.sorted` strict weak ordering at line 84. Guard `isFinite` on `imageSize` and all four box edges before computing ranges.

3. **`FindingSorter.sorted` violates strict weak ordering on `NaN`; `clamp` leaks `+.infinity`** — [FindingSorter.swift:12](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Sorting/FindingSorter.swift#L12), [FindingSorter.swift:33-38](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Sorting/FindingSorter.swift#L33-L38)
   - Unlike `assigningIDs`, `sorted` does not sanitize `NaN`: equal severity/category inputs `(2.0, .nan, 1.0)` create a cycle `A < B < C < A` via `lhs.offset < rhs.offset`, risking a runtime trap or broken order.
   - `clamp` lets `+.infinity` pass through unchanged when `videoDuration == nil`; handle `!t.isFinite` (e.g., map non-finite or `-.infinity` to `0`, and guard `+.infinity`).

4. **Perpendicular tip clamping aims tiny corner arrows away from the defect (SPEC §9 edge case)** — [ArrowGeometry.swift:89-94](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Geometry/ArrowGeometry.swift#L89-L94)
   - On `1000×1000` with `box = (0, 0, 10, 10)`, `side = .right` clamps `tip.y` to `inset = 20`, placing a horizontal arrow along `y = 20` completely below `box.maxY = 10` (pointing at empty space). Note SPEC §9 step 2 literally specifies clamping the tip, so this is a spec/geometry edge case to resolve (e.g., angle the shaft toward `edge`, or keep the tip aligned if unclipped).

5. **`Finding` drops valid findings when `id` is omitted or non-string (SPEC §5.2, §7.1)** — [Finding.swift:60](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/Finding.swift#L60)
   - The spec states the model's `id` is ignored and replaced client-side (`f1…`), so requiring `c.decode(String.self, forKey: .id)` drops otherwise valid findings; default via `(try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""`.

6. **`GEMINI_API_KEY` is undefined when `Secrets.xcconfig` is absent** — [Base.xcconfig:5](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/Config/Base.xcconfig#L5), [Info.plist:6](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/Config/Info.plist#L6)
   - `#include?` is valid optional syntax (confirmed in Apple docs), but without `GEMINI_API_KEY =` above line 5, an absent `Secrets.xcconfig` leaves the build setting undefined and `Info.plist` may retain literal `"$(GEMINI_API_KEY)"` instead of `""` (**unverified** in official Apple docs), violating [CLAUDE.md:55](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md#L55).

---

### Suggestions (Tests, Concurrency & Project Setup)

- **Test blind spots & missing edge cases:**
  - [NormalizedBoxTests.swift:12-17](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Tests/MechViewKitTests/NormalizedBoxTests.swift#L12-L17): `x` and `y` both equal `200`, so swapping `origin.x`/`origin.y` with their scales still passes; pick asymmetric inputs, and add landscape sizes, tiny/edge boxes, non-finite `CGSize`, and `Pass2Result` with `found: false` + valid `box_2d`.
  - [ArrowGeometryTests.swift:27](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Tests/MechViewKitTests/ArrowGeometryTests.swift#L27), [ArrowGeometryTests.swift:64-68](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Tests/MechViewKitTests/ArrowGeometryTests.swift#L64-L68): `expectArrow` uses half-open `CGRect.contains` (misses a tip on `maxX`/`maxY`) and skips `segmentIntersects`; `cornerBoxStaysInside` never checks tie-break (`right` > `bottom`). Add explicit portrait, tiny corner `(0,0,5,5)`, all four edges, and `NaN`/infinite `box`/`imageSize` tests.
  - [Pass1DecoderTests.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Tests/MechViewKitTests/Pass1DecoderTests.swift) & [FindingSorterTests.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Tests/MechViewKitTests/FindingSorterTests.swift): add bad `category`, missing/wrong-typed fields, `dtc_codes: null`, negative `timestamp_seconds` (clarify drop vs clamp against SPEC §7.1), `sorted` with `NaN`, and `assigningIDs` with `+.infinity`.
- **Xcode project & unreviewed files** ([project.pbxproj](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView.xcodeproj/project.pbxproj)):
  - Deployment target (`18.0`), Swift mode (`6.0`), `Sendable` conformances, and `Foundation`/`CoreGraphics`-only imports all conform; no Swift 6 concurrency issues found in reviewed sources.
  - Shared `.xcscheme` and `MechViewKit/Package.swift` were not in the provided `@file` paths and were not inspected.
  - `MechViewTests` ([project.pbxproj:114-134](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView.xcodeproj/project.pbxproj#L114-L134)) does not link `MechViewKit` or set `LD_RUNPATH_SEARCH_PATHS`; app-target tests importing `MechViewKit` may fail to resolve it (**unverified**). Local package linking on `MechView` (`XCLocalSwiftPackageReference` + `XCSwiftPackageProductDependency`) looks standard (`objectVersion = 90` **unverified**).
  - Attach `Base.xcconfig` to the `MechView` target rather than project-wide ([project.pbxproj:214,244](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView.xcodeproj/project.pbxproj#L214-L244)) so `GEMINI_API_KEY` isn't exposed to `MechViewTests`; never paste `xcodebuild -showBuildSettings` output.
  - Consider `Codable, Equatable` on `DroppedFinding` ([Pass1Decoder.swift:4](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/Pass1Decoder.swift#L4)) for `pass1.json` (SPEC §5.2).
## Pause B — Prompt 5 review of Tasks 6-11 (VS Code Gemini, Carbon, 2026-12-18)

_Raw answer, unedited._

### Must-Fix (Bugs & Spec Violations)

- **[1, 2] Non-atomic `RunState` read-modify-write** ([ReportPipeline.swift:241-247](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L241-L247), [GeminiVideoService.swift:53-58](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L53-L58), [FileInspectionStore.swift:109-115](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Storage/FileInspectionStore.swift#L109-L115)): `mutate` and `mutateState` suspend between `store.state(for:)` and `store.save(_:)`, so concurrent writers overwrite every field except `revision`; move atomic mutation onto `InspectionStore`.
- **[1] Revision corruption on resume** ([ReportPipeline.swift:118-120](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L118-L120), [ReportPipeline.swift:134-152](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L134-L152), [GeminiVideoService.swift:318-322](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L318-L322)): Resuming an unfinished revision after changing Playground settings runs with the new `config` without updating `r<N>/config.json`; if `r<N>/pass1.json` is missing while `r<N>/pass2/*.json` survived, re-running Pass 1 into `r<N>/` silently attaches stale Pass 2 boxes to new findings.
- **[1] Run wedged 47 h on missing remote file** ([GeminiVideoService.swift:76-79](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L76-L79), [GeminiVideoService.swift:132-144](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L132-L144), [GeminiVideoService.swift:172](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L172)): `state.upload` is cleared only on `.fileFailed`; if Files API returns 403/404 (20 GB project eviction, manual delete, or switched API key), every retry fails until 47 h elapses.
- **[1] Cancellation edge cases** ([GeminiVideoService.swift:276-290](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L276-L290), [GeminiVideoService.swift:380-383](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L380-L383), [ReportPipeline.swift:224-227](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L224-L227)): `describe(_:)` omits `(error as? URLError)?.code == .cancelled`, persisting transport cancellation in Pass 2 as a finding error and marking the run `.failed`; also, empty `findings` skips `checkCancellation()` in `runPass2`, advancing a cancelled run to `.pass2Done`.
- **[3] Gemini error & safety-block mapping** ([GeminiRESTClient.swift:82-88](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiRESTClient.swift#L82-L88), [GeminiRESTClient.swift:161-165](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiRESTClient.swift#L161-L165)): Invalid AI Studio keys return HTTP **400** (`API_KEY_INVALID`), not 401/403 (https://ai.google.dev/gemini-api/docs/troubleshooting), missing `.unauthorized`. HTTP 200 blocks (`promptFeedback.blockReason`) and non-text finishes (`SAFETY`/`MAX_TOKENS` with only `thought: true` parts, https://ai.google.dev/gemini-api/docs/api-errors) misreport as `malformedResponse`.
- **[3] Resumable upload-finalize retry** ([GeminiRESTClient.swift:53-57](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiRESTClient.swift#L53-L57), [GeminiRESTClient.swift:148-159](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiRESTClient.swift#L148-L159)): Retrying `upload, finalize` on 429/5xx re-uploads from `X-Goog-Upload-Offset: 0` instead of querying received bytes (`X-Goog-Upload-Command: query`, https://ai.google.dev/gemini-api/docs/files); server acceptance of offset `0` after partial receipt is **unverified**.
- **[5] End-of-clip extraction & temp video leak** ([FrameExtractor.swift:31-41](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/FrameExtractor.swift#L31-L41), [FrameExtractor.swift:57-64](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/FrameExtractor.swift#L57-L64), [VideoImporter.swift:17-24](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/VideoImporter.swift#L17-L24), [FileInspectionStore.swift:32-34](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Storage/FileInspectionStore.swift#L32-L34)): Clamping to container `durationSeconds - 3 * frameInterval` (~0.1 s) still throws under `.zero` tolerance on iPhone `.mov` clips where audio outlasts the video track by >0.1 s or under low-light VFR (clamp to the video track's `timeRange.end`). Also, `copyToTemporary` leaves multi-GB 4K picker copies orphaned in `tmp/` after `createRun` copies them again.
- **[7] Spec violations — dropped raw JSON/logs & missing frames** ([SPEC.md:60](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L60), [GeminiClient.swift:86-89](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiClient.swift#L86-L89), [GeminiVideoService.swift:170](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L170), [GeminiVideoService.swift:254](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L254), [ReportPipeline.swift:202](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L202)): Non-`generate` client calls omit raw JSON, and `GeminiVideoService` discards `GeminiResponse.rawJSON` and `CallLog` needed by the Playground ([SPEC.md:197](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L197)). Pass 2 resume also skips verifying `frames/<id>.jpg` exists ([GeminiVideoService.swift:318-322](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L318-L322)), allowing `.rendered` (`hasArrow: true`) with no `annotated/<id>.jpg`.
- **[6] False-green & missing tests** ([ReportPipelineTests.swift:339-351](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Tests/MechViewKitTests/ReportPipelineTests.swift#L339-L351), [ReportPipelineTests.swift:393-415](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Tests/MechViewKitTests/ReportPipelineTests.swift#L393-L415), [MediaTests.swift:40-44](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewTests/MediaTests.swift#L40-L44)): `secondStartWhileRunningIsIgnored` uses no latch, so it passes via the `.rendered` short-circuit ([ReportPipeline.swift:120](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L120)) if `first` finishes before `second` enters. `findingWithPass2Error...` fails all findings and never asserts `pass2Calls`, so it cannot fail if retry re-runs completed findings. Missing coverage: 47 h expiry, mid-poll resume (`isActive == false`), Pass 2/`rerunPass1` cancellation, audio track survival after composition fallback (`AVAssetExportSession` preserves `asset` audio tracks per https://developer.apple.com/documentation/avfoundation/avassetexportsession, whereas 10-bit HDR HEVC tone-mapping and iPhone Spatial Audio export with bare `AVMutableVideoComposition` at [VideoCompressor.swift:113](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/VideoCompressor.swift#L113) are **unverified**), and audio outlasting video at clip end.

### Suggestions (Optional)

- **[2] `FrameCache` & `AsyncStream`** ([FrameCache.swift:17](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/FrameCache.swift#L17), [FrameCache.swift:28-37](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/FrameCache.swift#L28-L37), [ReportPipeline.swift:69-77](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L69-L77), [ReportPipeline.swift:153](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L153)): `FrameCache`'s unstructured `Task` ignores Pass 2 cancellation, retains all JPEGs in RAM, `requests[key] = nil` can evict a newer retry task after re-entrancy, and `bucket(.infinity)` returns `0`. `updates()` uses `.unbounded` buffering without `finish()`, misses direct `ensureUpload` saves ([GeminiVideoService.swift:92](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L92)), and re-yields `.pass1Done` on Pass 2 errors.
- **[4] Redact HTTP error snippets** ([GeminiRESTClient.swift:164](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiRESTClient.swift#L164)): Run `Self.snippet(data)` through `Redactor` before `GeminiError.http`, as error descriptions persist to `pass2/<id>.json` and `state.json` (all other key paths are clean).
- **[3] Poll clock & thinking validation** ([GeminiClient.swift:103-114](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiClient.swift#L103-L114), [GeminiRunConfig.swift:17-23](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Prompts/GeminiRunConfig.swift#L17-L23), [GeminiRunConfig.swift:96-100](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Prompts/GeminiRunConfig.swift#L96-L100)): `waitUntilActive` sums `pollEvery` sleeps rather than wall-clock elapsed time; `.gemini25` allows budgets `< -1`, unversioned aliases hit `.unknown`, and some Gemini 3 Pro variants reject `minimal` (https://ai.google.dev/gemini-api/docs/thinking; exact variant support **unverified**).
- **[5, 7] Orientation, asset reuse & spec notes** ([VideoCompressor.swift:33-36](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/VideoCompressor.swift#L33-L36), [VideoCompressor.swift:49-53](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/VideoCompressor.swift#L49-L53), [FrameExtractor.swift:33](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/FrameExtractor.swift#L33)): `isUpright` omits `preferredTransform` ([SPEC.md:101](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L101), missing 180° flips), fallback letterboxes non-16:9 clips ([SPEC.md:25](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L25)), and `FrameExtractor` reloads `AVURLAsset` per candidate. [SPEC.md:116](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L116) contradicts itself on Gemini 4 default thinking (`high` vs `medium`/`low`); [FileInspectionStore.swift:84](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Storage/FileInspectionStore.swift#L84) writes full `systemInstruction` instead of a prompt hash ([SPEC.md:79](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L79)).
## Pause C — Prompt 6 review of Tasks 12-14 (VS Code Gemini, Carbon, 2026-12-19)

### Must-Fix (Bugs & Spec Violations)

1. **[3] Screen locks & progress freezes during Retry** ([RunViewModels.swift:280-289](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L280-L289), [RunViewModels.swift:319-325](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L319-L325), [RunViewModels.swift:378-383](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L378-L383)): `retry()` keeps `isRetrying = true` until `pipeline.start` finishes all stages, freezing `statusText` on `"Retrying…"`. Because `stage` stays `.failed` until the retried stage completes and `isActive` ignores `isRetrying`, `idleTimer` stays off (screen locks mid-upload) and `steps` keeps the red failure icon; leaving and reopening mid-retry also shows `"Something went wrong"`.
2. **[3, 8] Playground reruns show wrong Home/Processing state** ([RunViewModels.swift:47-54](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L47-L54), [RunViewModels.swift:313-315](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L313-L315), [RunViewModels.swift:398](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L398)): `hasReport` checks `latestReportRevision` across past revisions (`r1`), not `state.revision`. If `r2` fails in Upload/Pass 1, Home shows `Partial`, Processing falsely says `"Some arrows couldn't be placed."` ([SPEC.md:92](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L92)), and `"Open report"` opens stale `r1`. While `r2` runs, Home shows `Ready` and `ReportView` never observes updates.
3. **[1, 8] Box halo covers tiny defects; arrowheads clip at edges; low yellow contrast on white** ([AnnotatedImageRenderer.swift:18-34](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/AnnotatedImageRenderer.swift#L18-L34), [AnnotatedImageRenderer.swift:52](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/AnnotatedImageRenderer.swift#L52), [AnnotatedImageRenderer.swift:63-68](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/AnnotatedImageRenderer.swift#L63-L68), [AnnotatedImageRenderer.swift:91-113](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/AnnotatedImageRenderer.swift#L91-L113)): `y/x` order and `format.scale = 1` are right, but the always-drawn box stroke + white halo (`0.012 * short`, ~6.5 px inward per side at 1080p) covers small defects ([SPEC.md:24](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L24)) and clips at image edges. Because `tip` never shifts sideways ([SPEC.md:188](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L188)), arrowhead wings (`0.0215 * short` half-width with border > `2%` tail inset) clip off-frame near edges. On bright/white frames, the white-only halo vanishes, leaving `#F9A825` yellow at 1.97:1 contrast.
4. **[2] UI contrast failures in Light & Dark Mode** ([SeverityStyle.swift:7-15](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/SeverityStyle.swift#L7-L15), [ReportView.swift:60-65](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ReportView.swift#L60-L65), [ReportView.swift:111-114](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ReportView.swift#L111-L114), [HomeView.swift:190-209](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/HomeView.swift#L190-L209)): White subheadline/caption text on `#E53935` red is 4.23:1 (below WCAG AA 4.5:1; worse at `0.45` opacity on zero-count headers). `StatusChip` draws `#F9A825` `"Partial"` at 1.77:1 in Light Mode and `#2E7D32`/`#E53935` at ~2.8–3.3:1 in Dark Mode.
5. **[3] Unprotected >3-min copy, temp leak, & duplicate report push** ([HomeView.swift:57-62](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/HomeView.swift#L57-L62), [HomeView.swift:111-112](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/HomeView.swift#L111-L112), [RunViewModels.swift:82](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L82), [RootView.swift:57-60](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RootView.swift#L57-L60)): `isLoadingPick` resets before the >3-min dialog, so `"Analyze anyway"` copies large videos with controls enabled and no spinner. Force-quitting during that dialog strands `pending.url` in `tmp`. `showReport` lacks a `path.last != .report(id)` guard, so double-tapping `"Open report"` (or `onFinished` while viewing a partial report) pushes duplicate `ReportView`s.
6. **[4, 8] Playground validation, config reset, & redaction gaps** ([PlaygroundViewModel.swift:15-31](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/PlaygroundViewModel.swift#L15-L31), [PlaygroundViewModel.swift:189-191](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/PlaygroundViewModel.swift#L189-L191), [PlaygroundView.swift:149-155](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/PlaygroundView.swift#L149-L155)): `budget(from:)` silently turns non-integers into `.unset` and allows `0` on `gemini-2.5-pro` or out-of-range budgets (`2.5-pro` requires `-1` or `128…32768`; `2.5-flash` `0…24576`: https://ai.google.dev/gemini-api/docs/thinking). `.unknown` models retain `thinkingLevel` (risking HTTP 400); `allowsUnset = false` on Gemini 3/4 leaves no `Picker` tag if `.unset` is decoded; empty `systemInstruction` is unvalidated. `PlaygroundConfigStore.reset()` ([PlaygroundConfigStore.swift:31](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/App/PlaygroundConfigStore.swift#L31)) has no UI button ([SPEC.md:197](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L197)), and `resumeIfNothingIsDriving` ([RunViewModels.swift:408](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L408)) overrides `r<N>/config.json` with live `UserDefaults`. The key isn't stored in `UserDefaults`, but `Redactor` lacks the actual loaded `apiKey`, and [RunViewModels.swift:308](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L308) / [RunViewModels.swift:482](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L482) omit `Redactor`.
7. **[5] `@MainActor` reentrancy races & unnecessary `nonisolated(unsafe)`** ([PlaygroundViewModel.swift:336-358](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/PlaygroundViewModel.swift#L336-L358), [RunViewModels.swift:108-119](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L108-L119), [RunViewModels.swift:358-365](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L358-L365), [PlaygroundConfigStore.swift:12](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/App/PlaygroundConfigStore.swift#L12)): `loadLastResult()` doesn't recheck `selectedRunID == run` after `await`s; overlapping `refresh()` calls can overwrite `rows` out-of-order; updates buffered in `observe()` before `loadStoredState()` can regress `state` backwards. Making `RunConfigProviding` `@MainActor` eliminates `nonisolated(unsafe)`.
8. **[6] Blind spots in renderer, retry, & UI tests** ([AnnotatedImageRendererTests.swift:221-236](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewTests/AnnotatedImageRendererTests.swift#L221-L236), [ViewModelTests.swift:516-542](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewTests/ViewModelTests.swift#L516-L542), [UITests.swift:48](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewUITests/UITests.swift#L48), [UITests.swift:82-88](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewUITests/UITests.swift#L82-L88)): `arrowTipLandsOnGeometryTip` checks distances symmetric under swapping `tip` and `tail` (a backwards arrow passes) and skips white/black frames, tiny boxes, and edge clipping. Fake pipelines mask the `retry()` hang/lock bugs. `UITests` indexes `cards` inside `LazyVStack` (breaks if off-screen cards recycle, unverified threshold), counts `descendants(matching: .any)` for `"home.runRow"` (`List` may duplicate IDs on cell/button, unverified), and omits `report.header`, `report.error`, `home.keyBanner`, `"Open report"` tap, `"Mechanic's words"` (no ID), and Playground pickers/steppers (no IDs).

### Suggestions & Release Safety

- **[2, 8] Report UX, Dynamic Type, & local images** ([ReportView.swift:56-135](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ReportView.swift#L56-L135), [RunViewModels.swift:297](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L297), [RunViewModels.swift:456](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L456)): Omit `"Measured: —"` when `nil`; show inspection date; hide `"Arrow not placed"` when `imageURL == nil` and soften customer wording; make `emptyMessage` neutral for clean inspections; rename `"Finding the defects…"` to `"Locating parts in frames…"` ([CLAUDE.md:3](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md#L3)). Adapt `HStack` headers/rows and fixed-width Playground fields ([PlaygroundView.swift:48](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/PlaygroundView.swift#L48), [PlaygroundView.swift:104](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/PlaygroundView.swift#L104)) for Accessibility Dynamic Type, keep the screen awake during Playground/Home uploads, move `FileManager` calls off `@MainActor` ([RunViewModels.swift:214](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L214), [RunViewModels.swift:517](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L517)), and replace `AsyncImage` for local JPEGs (avoids `LazyVStack` spinner jumps and potential `URLCache` staleness on retry, unverified for `file://`).
- **[7] Release safety**: Clean — all fixture code and `-UITestFixture` handling are `#if DEBUG`-gated in [UITestFixtures.swift:1-315](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/App/UITestFixtures.swift#L1-L315) and [AppEnvironment.swift:94-116](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/App/AppEnvironment.swift#L94-L116).

## Gate 4 final — Prompt 8 review + seams audit (VS Code Gemini, Carbon, 2026-12-19)

### Part 1: Milestone 1 Implementation Review

#### Must-Fix (Bugs & Spec Ambiguities)

1. **`ProcessingView` can hang spinning forever when an auto-resumed run fails at an earlier stage** — [RunViewModels.swift:417-429](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L417-L429), [RunViewModels.swift:506-529](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L506-L529), [ReportPipeline.swift:135-140](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L135-L140).
   *Reason:* `resumeIfNothingIsDriving()` restarts an orphaned run while leaving `isCatchingUp = true` (unlike `retry()`, which sets `isCatchingUp = false` at [RunViewModels.swift:446](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L446)). If stored `state.stage` is `.uploaded` (`order = 6`) or `.pass1Done` (`order = 8`) and resume falls back to re-uploading a >47 h expired file or re-compressing a missing `compressed.mp4` and fails (`failedStage = .uploading` → `order = 5`, `.compressed` → `order = 3`), `update.isBehind(state)` is `true`: the terminal `.failed` update is dropped, leaving the spinner active and `isIdleTimerDisabled` stuck `true`.

2. **Pass 1 system instruction contradicts itself on spoken Green threshold measurements** — [DefaultSystemInstruction.swift:10-14](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Prompts/DefaultSystemInstruction.swift#L10-L14), [DefaultSystemInstruction.swift:19](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Prompts/DefaultSystemInstruction.swift#L19), [SPEC.md:171-180](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L171-L180).
   *Reason:* All four severity rules match SPEC §8 (pads red `<= 3 mm`, tires red `< 3/32"`, resting-only battery red `< 12.0 V`, cosmetic green vs painted-panel body-rust yellow), but line 19 says *"Include green findings only when the mechanic explicitly mentions the item as good or fine"*, and line 14 calls cosmetic items *"an exception to the green-findings rule below"*—implying a spoken green measurement without `"good"`/`"fine"` (e.g., `"front tread is 8/32"`) should be omitted.

#### Suggestions (Optional Hardening)

3. **Unscrubbed failure log in live test and raw non-`GeminiError` text on disk** — [LiveSmokeTests.swift:91](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewTests/LiveSmokeTests.swift#L91), [GeminiVideoService.swift:475-480](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L475-L480).
   *Reason:* Line 91 prints `state.failureMessage` without `LiveSmoke.scrub(..., key: key)` (used at line 109), and `describe(_:)` persists non-`GeminiError` descriptions to `pass2/<id>.json` without `Redactor.redact(text:)` (UI views remain protected by `TextRedactor(secrets: [apiKey])` in [AppEnvironment.swift:102](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/App/AppEnvironment.swift#L102)).

4. **Manual Retry ignores the revision's saved `r<N>/config.json`** — [RunViewModels.swift:452](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L452) vs [RunViewModels.swift:484](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L484), [ReportPipeline.swift:210](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L210).
   *Reason:* Retrying a partial Pass 2 run after editing Playground settings passes live `configProvider.runConfig()` instead of `savedConfig`, mixing models within revision `r<N>` and writing the new `modelID` into `report.json`. (Note: [PlaygroundConfigStore.swift:24-27](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/App/PlaygroundConfigStore.swift#L24-L27) persists the full `systemInstruction` in `UserDefaults`, so any device with saved Playground edits predating the cosmetic-rust rule needs a Reset.)

5. **Redundant end-of-clip Pass 2 calls when audio outlasts video, plus `hasArrow` naming** — [FrameExtractor.swift:93-95](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/FrameExtractor.swift#L93-L95), [GeminiVideoService.swift:419](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L419), [InspectionReport.swift:51](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/InspectionReport.swift#L51).
   *Reason:* `FrameExtractor.durationSeconds` exposes container duration rather than `videoEndSeconds`, so `candidateTimestamps` near clip end can emit 3 `FrameCache` buckets that clamp to the same final video frame; separately, `hasArrow` is `true` whenever `box != nil`, even when [AnnotatedImageRenderer.swift:82](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/AnnotatedImageRenderer.swift#L82) draws `.outlineOnly`.

6. **Three vacuous / non-failing test assertions** — [UITests.swift:45-60](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewUITests/UITests.swift#L45-L60), [ArrowGeometryTests.swift:204-211](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Tests/MechViewKitTests/ArrowGeometryTests.swift#L204-L211), [AnnotatedImageRendererTests.swift:311-321](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewTests/AnnotatedImageRendererTests.swift#L311-L321).
   *Reason:* `testPlaygroundOpensOnLongPressOfHomeTitle` asserts *"Dismissing the confirmation resets nothing"* without modifying or checking any setting; `tinyImagesDoNotTrap` only asserts inside `if case .arrow`, which never executes because all three sizes return `.outlineOnly`; `writesSampleWhenRequested` early-returns as passed instead of `.enabled(if:)`.

#### Verified Clean Checks

- **Double uploads, storage & API rules:** Pre-`await` task registration ([ReportPipeline.swift:53](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L53)), pre-poll upload persistence ([GeminiVideoService.swift:97-102](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L97-L102)), atomic temp-file renames ([FileInspectionStore.swift:185-200](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Storage/FileInspectionStore.swift#L185-L200)), prompt part ordering ([PromptBuilder.swift:89-101](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Prompts/PromptBuilder.swift#L89-L101)), `x-goog-api-key` header auth, `responseJsonSchema` (https://ai.google.dev/gemini-api/docs/structured-output), and 47 h staleness vs 48 h Files API expiry + wrapped/unwrapped file DTOs ([GeminiRESTClient.swift:259-281](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiRESTClient.swift#L259-L281); https://ai.google.dev/api/files) are sound. (`gemini-4-hydrogen` / `thinkingLevel` specifics and whether `X-Goog-Upload-URL` finalize permanently omits `x-goog-api-key` are **unverified** in public Google docs, though confirmed live in [VALIDATION.md:11-12](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/VALIDATION.md#L11-L12).)
- **Swift 6 concurrency & Release fixtures:** Strict Swift 6 builds across targets; AVFoundation objects stay task-local; zero-tolerance + `appliesPreferredTrackTransform` are set ([FrameExtractor.swift:20-27](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/FrameExtractor.swift#L20-L27)). `@concurrent` off-main-actor `UIGraphicsImageRenderer` drawing ([AnnotatedImageRenderer.swift:40-61](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/AnnotatedImageRenderer.swift#L40-L61)) is valid per Swift 6 SDK non-`@MainActor` signatures, though explicit background-thread guarantees in Apple prose docs (https://developer.apple.com/documentation/uikit/uigraphicsimagerenderer) and upright portrait output from `AVAssetExportPreset1280x720` are **unverified** (mitigated by the composition fallback in [VideoCompressor.swift:28-39](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/VideoCompressor.swift#L28-L39)). Debug fixtures are completely compiled out of Release via `#if DEBUG` ([UITestFixtures.swift:1-330](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/App/UITestFixtures.swift#L1-L330), [AppEnvironment.swift:114-137](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/App/AppEnvironment.swift#L114-L137), [project.pbxproj:305-332](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView.xcodeproj/project.pbxproj#L305-L332)).

---

### Part 2: Enterprise Architectural Seams Audit

1. **Multi-tenant scoping metadata:** **Missing.**
   - *Evidence:* [RunState.swift:28-42](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/RunState.swift#L28-L42) and [InspectionReport.swift:15-21](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/InspectionReport.swift#L15-L21) have `schemaVersion` and UUID `id`/`runID` (and [Finding.swift:12-23](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/Finding.swift#L12-L23) stays pure AI schema), but lack `organizationId`, `locationId`, `technicianId`, `vehicleId`, and `repairOrderNumber`.
   - *Gap:* **Bucket A** (optional `String? = nil` fields on `RunState`/`InspectionReport`).

2. **Non-destructive editable annotations:** **Partially satisfied.**
   - *Evidence:* Raw `frames/<id>.jpg`, `pass2/<id>.json` (`box_2d`, `usedTimestamp`, `found`), immutable `pass1.json`, and derived `annotated/<id>.jpg` are stored separately ([GeminiVideoService.swift:274-275](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L274-L275), [GeminiVideoService.swift:462-465](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiVideoService.swift#L462-L465), [ReportPipeline.swift:203-206](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L203-L206)). However, `ReportFinding` ([InspectionReport.swift:4-12](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/InspectionReport.swift#L4-L12)) omits `box`/`usedTimestamp`, no mutable `Annotation` or finding-override overlay model exists, and `Annotating` ([PipelineProtocols.swift:20-22](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/PipelineProtocols.swift#L20-L22)) only accepts `NormalizedBox?`.
   - *Gap:* **Bucket A** for optional `box`/`usedTimestamp` on `ReportFinding` and standalone `Annotation`/override models; **Bucket B** for wiring overrides into `Annotating` and `ReportPipeline.render`.

3. **Lifecycle and audit timestamps separate from pipeline stage:** **Missing** (though `RunStage` in [RunState.swift:5-7](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/RunState.swift#L5-L7) is cleanly kept pipeline-only and `createdAt` exists).
   - *Evidence:* No `InspectionStatus` enum or `updatedAt` field exists on `RunState` ([RunState.swift:28-42](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/RunState.swift#L28-L42)).
   - *Gap:* **Bucket A** to add `InspectionStatus` and optional `status`/`updatedAt` fields; **Bucket B** to auto-stamp `updatedAt` inside [FileInspectionStore.swift:54-68](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Storage/FileInspectionStore.swift#L54-L68) (needs clock injection and alters exact-equality store tests).

4. **Protocol boundaries:** **Partially satisfied** (all M1 seams satisfied; M2–M4 entity/provider protocols intentionally deferred).
   - *Evidence:* `GeminiClient`, `RequestAuthorizer`, `HTTPTransport`, raw JSON responses ([GeminiClient.swift:56-99](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiClient.swift#L56-L99)), default-empty `tools: [JSONValue]` ([GeminiRunConfig.swift:44](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Prompts/GeminiRunConfig.swift#L44), [PromptBuilder.swift:127](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Prompts/PromptBuilder.swift#L127)), and media/pipeline protocols ([PipelineProtocols.swift:4-22](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/PipelineProtocols.swift#L4-L22)) are cleanly decoupled. However, [AppEnvironment.swift:62](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/App/AppEnvironment.swift#L62) types `store` as concrete `FileInspectionStore` (**Bucket A** to widen to `any InspectionStore`), and `InspectionStore.url(for:run:)` ([InspectionStore.swift:21](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Storage/InspectionStore.swift#L21)) leaks local filesystem assumptions into [ReportPipeline.swift:165-175](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L165-L175) and [RunViewModels.swift:661-664](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L661-L664) via direct `FileManager` checks (**Bucket B**, alongside future `InspectionRepository`, `VehicleEnrichmentProvider`, and `ShopSystemAdapter`).

- **Single-shop / single-vehicle / single-user check:** Nothing costly is hard-coded. Runs and active tasks are keyed by inspection `UUID` ([FileInspectionStore.swift:115-117](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Storage/FileInspectionStore.swift#L115-L117), [ReportPipeline.swift:26](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Pipeline/ReportPipeline.swift#L26)), with no singleton shop/vehicle/user state; the single Info.plist key and `UserDefaults` Playground config already sit behind `RequestAuthorizer` and `RunConfigProviding`.

## M2 slice 1 research — Prompt 9 (VS Code Gemini, Carbon, 2026-12-19)
Raw answer saved verbatim; Claude verified the endpoints with live requests the same day (results in `docs/superpowers/specs/2026-12-19-m2-vehicle-slice1-design.md`): vPIC example matches except Trim/Series placement; recallsByVehicle returns HTTP 400 with an empty results body for a non-matching model; a garbage VIN decodes to a wrong make with ErrorCode 6,8,11.

Per [GEMINI.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/GEMINI.md), [ROADMAP.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/ROADMAP.md#L35-L43), and [SPEC.md §15](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L225-L233): keep `Sendable` `VehicleDataProvider` + VIN validation in UIKit-free `MechViewKit`, keep `VisionKit` in `MechView`, store vehicle/recall snapshots on `InspectionReport`/`RunState` (`vehicleId`, leaving `pass1.json` untouched), and never pass the VIN to `PromptBuilder` or `GeminiClient`. Ordered by importance:

### 1. vPIC VIN Decode (Q1)
- **URL:** `https://vpic.nhtsa.dot.gov/api/vehicles/DecodeVinValues/{VIN}?format=json` (accepts optional `&modelyear={YYYY}` and `*` wildcards for partial VINs). Docs: https://vpic.nhtsa.dot.gov/api/
- **Envelope:** `{"Count": Int, "Message": String, "SearchCriteria": String, "Results": [[String: String]]}` — `Results` has one flat dictionary (~150 keys); **every value is a `String`**.
- **Exact fields:** `ModelYear`, `Make`, `Model`, `Trim`, `Series`, `BodyClass`, `VehicleType`, `EngineCylinders`, `DisplacementL` (also `DisplacementCC`, `DisplacementCI`), `EngineModel`, `FuelTypePrimary` (`FuelTypeSecondary`), `EngineHP` (`EngineHP_to`), `DriveType`, `TransmissionStyle` (`TransmissionSpeeds`), `PlantCountry`.
- **Errors & missing values:** Unsubmitted/unknown values return `""` (occasionally `"Not Applicable"`), **not** `null`. Diagnostics: `ErrorCode` (`"0"` = clean; else comma-separated codes like `"1"`, `"6"`, `"1,14"`), `ErrorText`, `SuggestedVIN` (`""` unless a fix is inferred), `AdditionalErrorText`.
- **Documented example (`5UXWX7C5*BA` + `modelyear=2011`):** `Make:"BMW"`, `Model:"X3"`, `ModelYear:"2011"`, `Series:"xDrive35i"`, `Trim:""`, `BodyClass:"Sport Utility Vehicle (SUV)/Multi-Purpose Vehicle (MPV)"`, `VehicleType:"MULTIPURPOSE PASSENGER VEHICLE (MPV)"`, `EngineCylinders:"6"`, `DisplacementL:"3.0"`, `EngineHP:"300"`, `FuelTypePrimary:"Gasoline"`, `DriveType:"AWD/All-Wheel Drive"`, `PlantCountry:"GERMANY"`, `ErrorCode:"6"`, `ErrorText:"6 - Incomplete VIN"`, `SuggestedVIN:""`, `AdditionalErrorText:""`.

### 2. Recalls API & Model Normalization (Q2)
- **No public VIN-based recall API exists.** NHTSA's VIN lookup (https://www.nhtsa.gov/recalls) is web/CAPTCHA-gated against OEM feeds. `api.nhtsa.gov` returns **model-level campaigns** (not VIN-specific unrepaired status)—label UI *"Recalls for YYYY Make Model (verify VIN completion)"*, not guaranteed open recalls. Docs: https://www.nhtsa.gov/nhtsa-datasets-and-apis
- **URL:** `https://api.nhtsa.gov/recalls/recallsByVehicle?make={MAKE}&model={MODEL}&modelYear={YEAR}`
- **Envelope & fields:** `{"Count": Int, "Message": String, "results": [...]}` (lowercase `results`). Keys: `NHTSACampaignNumber`, `Component`, `Summary`, `Consequence` (**decode fallback `Conequence`**, a known legacy typo), `Remedy`, `ReportReceivedDate` (`DD/MM/YYYY`), `Manufacturer`, `Notes` (`String?`), `parkIt` (`Bool`, Do-Not-Drive), `parkOutSide` (`Bool`, capital `S`), `overTheAirUpdate` (`Bool?`).
- **Model exactness & normalization:** `model` requires an exact Recalls-catalog match (case-insensitive). vPIC's `GetModelsForMakeYear` (`https://vpic.nhtsa.dot.gov/api/vehicles/GetModelsForMakeYear/make/{make}/modelyear/{year}?format=json`) only lists vPIC names; to bridge vPIC → Recalls, query the **Recalls catalog**:
  `https://api.nhtsa.gov/products/vehicle/models?modelYear={YEAR}&make={MAKE}&issueType=r` (and `/products/vehicle/makes?modelYear={YEAR}&issueType=r`), envelope `{"count", "message", "results": [{"modelYear", "make", "model"}]}`.

### 3. Top 5 Shop Failure Modes (Q6)
1. **Recall model-name mismatch** (vPIC `"F-150"`/trim vs Recalls `"F150"`/series): Fetch `products/vehicle/models?...&issueType=r`, try exact then alphanumeric/prefix match, and show a model picker on 0 or >1 matches—never silently show `"0 recalls"`.
2. **Non-zero vPIC `ErrorCode` with usable partial data** (`"1"` check digit, `"6"` incomplete, `"14"` unmapped positions): Keep populated `Make`/`Model`/`ModelYear`, show `ErrorText` as a warning, and offer one-tap replacement if `SuggestedVIN` is non-empty.
3. **Offline bay / NHTSA outage:** Persist the raw VIN immediately (`vehicleId` seam) without blocking video capture or `ReportPipeline`; retry enrichment asynchronously and distinguish *"Recalls unchecked (offline)"* from *"0 recalls"*.
4. **Pre-1981 or non-17-char VINs:** Allow `<17`-char entry with manual Year/Make/Model fields, skipping 17-char checksum enforcement and automatic VIN decode.
5. **Non-US / grey-market vehicles:** ISO 3779 check digits are optional outside North America and foreign WMIs often lack US vPIC/recall records (`ErrorCode` `8`/`14`). Treat checksum mismatch as an overridable warning and note US-only recall coverage.

### 4. iOS VIN Scanning & Checksum (Q4)
- **Symbologies & OCR:** Pass `.barcode(symbologies: [.code39, .dataMatrix, .code128, .qr, .pdf417])` and `.text()` (`TextContentType` has no VIN preset) to `DataScannerViewController` (https://developer.apple.com/documentation/visionkit/datascannerviewcontroller, https://developer.apple.com/documentation/vision/vnbarcodesymbology). Door-jamb stickers use **Code 39** (strip a leading `'I'` on 18-char domestic barcodes if trailing 17 chars pass checksum; prefix rule **unverified** in Apple/NHTSA docs) and **Data Matrix**; registrations use **PDF417**. Windshield plates rely on `.text()`, where glare and `0/O`, `1/I`, `8/B`, `5/S`, `2/Z` swaps require `[A-HJ-NPR-Z0-9]{17}` filtering + checksum validation.
- **Support, permissions & Simulator:** `isSupported` requires A12+/Neural Engine and **returns `false` on iOS Simulator** (device required). **Trap:** `isAvailable` (https://developer.apple.com/documentation/visionkit/datascannerviewcontroller/isavailable) is `false` while `AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined`. Gate the Scan button on `isSupported`, call `AVCaptureDevice.requestAccess(for: .video)` on `.notDetermined`, then check `isAvailable` before `startScanning()`; show manual entry + Settings link if denied/restricted.
- **`Info.plist`:** `NSCameraUsageDescription` — *"MechView uses the camera to record inspection walkarounds and scan vehicle VIN barcodes or labels."*
- **Checksum (49 CFR Part 565):** 17 chars; **`I`, `O`, `Q` excluded**. Transliterate `0–9` literally; `A–H=1–8`, `J–N=1–5`, `P=7`, `R=9`, `S–Z=2–9`. Multiply by weights `[8,7,6,5,4,3,2,10,0,9,8,7,6,5,4,3,2]`; `sum % 11` (`10` → `'X'`) must match **position 9**.

### 5. Limits, Terms & HTTPS (Q3)
- **Auth & URLs:** No key or registration. Stable HTTPS bases: `https://vpic.nhtsa.dot.gov/api` and `https://api.nhtsa.gov`.
- **Quotas:** vPIC has no daily quota (~1,000–2,000 req/min capacity), enforces automated traffic throttling, and requests nights/weekends ET for bulk `DecodeVinValuesBatch` jobs (https://vpic.nhtsa.dot.gov/api/). `api.nhtsa.gov` also throttles bursts; exact numeric RPM/RPD is **unverified** (undocumented on `nhtsa.gov`).
- **Commercial use & attribution:** Public-domain US Government open data (https://www.nhtsa.gov/privacy-policy), usable commercially "as-is." No mandatory citation text is documented (**unverified** beyond prohibiting NHTSA/DOT seal or endorsement claims); add a brief NHTSA source/as-is disclaimer on reports.

### 6. Privacy, App Store & ATS (Q5)
- **Nutrition label & manifest:** Apple defines **"Collect"** as off-device transmission accessed longer than needed to service the request in real time by you or third-party partners (https://developer.apple.com/app-store/app-privacy-details/). Direct, ephemeral device-to-`*.gov` VIN lookups (no user/device ID, no developer server) involve no partner tracking; whether App Review ever treats VINs as unlinked *"Other User Content"* is **unverified** in Apple's docs. Still bundle `PrivacyInfo.xcprivacy` (`NSPrivacyTracking = false`, empty `NSPrivacyCollectedDataTypes`) for Required Reason APIs (`NSPrivacyAccessedAPICategoryUserDefaults`: `CA92.1`, https://developer.apple.com/documentation/bundleresources/privacy-manifest-files).
- **ATS & entitlements:** Default ATS works (TLS 1.2+ HTTPS); no special iOS entitlements needed.
## M2 slice 1 plan review — Prompt 10 (VS Code Gemini, Carbon, 2026-12-19)

Review of [2026-12-19-m2-vehicle-slice1.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/superpowers/plans/2026-12-19-m2-vehicle-slice1.md) against [2026-12-19-m2-vehicle-slice1-design.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/superpowers/specs/2026-12-19-m2-vehicle-slice1-design.md).

### Bugs / Spec Violations (Must Fix)

1. **`ModelMatcher` can pick the wrong vehicle's recalls or trap 0-recall cars** (Task 4, Interfaces & Step 1):
   - In Swift, `s.hasPrefix("")` is `true`: an empty `vPICModel` (`""`) with a 1-item catalog (or `""` in catalog) returns `.unique`.
   - Non-token prefix matching equates `"CX-3"` with `"CX-30"`. Worse, if `products/vehicle/models?...&issueType=r` omits 0-recall models (**unverified** in NHTSA docs), `"Mustang"` uniquely prefix-matches `"MUSTANG MACH-E"` (showing wrong recalls/`parkIt`), while a 0-recall model with no prefix match hits `.none` → `.needsModelPick` of unrelated models (or `candidates: []` when the whole make/year has 0 recalls or returns HTTP 400).
   - **Fix:** Reject empty strings; send prefix matches to `.needsModelPick` instead of `.unique`; handle empty/400 `models` catalogs without an empty picker; treat `recallsByVehicle` HTTP 400 as "no match" only when JSON decodes to `{Count: 0, results: []}` (without re-looping `.needsModelPick` on `modelOverride`).

2. **Compile-breaking Swift 6 protocol and model mismatches** (Tasks 2–5, Interfaces & Step 1):
   - `RecallLookup.Status` (`enum Status: Codable`, Task 2 L47) has associated values and omits `: Sendable, Equatable`, breaking `RecallLookup: Sendable, Equatable`.
   - `VehicleDataProvider` (Task 3 L53) omits `recalls(for:modelOverride:)` (added only on `NHTSAVehicleProvider` in Task 4 L60), so `VehicleViewModel.pickModel(_:)` cannot call it via `any VehicleDataProvider` (Task 5 L65).
   - `decode(_ vin: VIN)` (Task 3 L53) lacks `modelYear: String? = nil`, contradicting Task 3 Step 1 (`"&modelyear= only when given"`), and Task 3's partial `NHTSAVehicleProvider` won't compile without stubbing `recalls(for:)`.
   - `Recall.reportReceivedDate: String` (Task 2 L47) lacks a parsed `Date?`, contradicting Design L46 and Task 4 Step 1 (`receivedDateParsesDDMMYYYYWithStringFallback`).

3. **Offline decode cannot retry; double-tap and sheet-close races** (Task 3 L53; Task 5 L65–66; Task 6 L71):
   - Fully offline lookups throw `.offline` in `decode` (`record?.vehicle == nil`). Task 5 only provides `retryRecalls()` and tests offline *after* decode succeeded, leaving `vehicle.retry` broken when `vehicle == nil`. Add a unified `retry()` (re-running `lookUp` when `vehicle == nil`) and test `decode` throwing `.offline`, plus Call 2 succeeding and Call 3 failing.
   - `store.write` is `async` ([InspectionStore.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Storage/InspectionStore.swift#L18)): `lookUp`, `retryRecalls`, and `pickModel` must guard `phase != .checking` and set `phase = .checking` synchronously on `@MainActor` *before* `await store.write`. Clear stale `vehicle`/`recalls` only when normalized `vinText` changes.
   - `Button`-spawned `Task`s outlive `VehicleSheet`; if cancelled on dismiss, `CancellationError` / `URLError(.cancelled)` is unmapped in `VehicleLookupError` and non-throwing `recalls(for:)`, overwriting `vehicle.json` with `.notChecked` or stranding `phase == .checking`. Ignore cancellation before mutating disk/state and test mid-request sheet dismissal.

4. **Silent `RunState.scope` no-op and incomplete VIN-privacy test** (Task 2 Step 1; Task 5 Step 1):
   - `RunState.scope` is `nil` on M1 runs ([RunState.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/RunState.swift#L43)): inside `store.update`, `state.scope?.vehicleId = vin.value` is a no-op, while `state.scope = .init(vehicleId: ...)` wipes sibling fields. Use `var s = state.scope ?? .init(); s.vehicleId = vin.value; state.scope = s` (always normalized `VIN.value` for M2 history).
   - Task 2's `vinNeverAppearsInAGeminiRequest` omits `state.scope?.vehicleId` (added in Task 5). Set both `vehicle.json` and `scope.vehicleId`, run Pass 1, Pass 2, and `rerunPass1`, and check requests plus `pass1.call.json`, `config.json`, and `report.json`.

5. **`ReportView` wiring, empty-report bug, and missing Task 6 controls** (Task 6 L70–72; Task 7 L76–77):
   - [ReportView.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ReportView.swift#L22-L35) skips `loadedContent` when `model.isEmpty`, hiding vehicle UI on 0-finding reports.
   - `makeVehicleModel: () -> VehicleViewModel` leaves ownership unspecified: `ReportView` must own one `@State` instance (initialized lazily in `.task` to avoid throwaway `@Observable` allocations on [RootView.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RootView.swift#L54) re-renders), call `await vehicleModel.load()` on appear, and pass it to `VehicleSheet`.
   - Task 6 Step 1 omits "Use suggested VIN" (and its accessibility ID), `vehicle.override`, and `vehicle.modelPicker`, and hardcodes `"Recalls not checked (offline)"` for 5xx/empty-make reasons. Task 7's UI test must type a valid 17-char VIN, not partial `5UXWX7C5*BA`.

6. **Percent-encoding and brittle NHTSA decoding** (Task 3 Step 3; Task 4 Step 1):
   - `CharacterSet.urlPathAllowed` permits `/` (Apple `CharacterSet` docs), so an overridden VIN with `/` or `""` breaks `DecodeVinValues/{VIN}`; `URLComponents.queryItems` leaves `+` unencoded (Apple `URLComponents` docs), risking `+` → space in `make`/`model` (**unverified** on `api.nhtsa.gov`; encode `+` as `%2B`).
   - Decoding `Results[0]` as `[String: String]` fails if any of ~154 keys is `null` (**unverified** in NHTSA docs) or `HTTPTransport` throws `GeminiError.malformedResponse` ([HTTPTransport.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/HTTPTransport.swift#L42)); decode a `String?` struct, trim spaces splitting `ErrorCode`, require non-empty `make`/`model`/`modelYear` for `trusted`, and restore Design L58's recall bool/string test.

### Suggestions (Privacy, Compatibility, Extensibility & Hygiene)

- **Ephemeral NHTSA `URLSession` & ATS** (Task 5 L64): `URLSessionConfiguration.default` caches full VIN URLs in SQLite `Cache.db` and leaves `timeoutIntervalForResource` at 7 days (Apple docs); use `.ephemeral` with 15 s request / 30 s resource timeouts. Default ATS permits modern HTTPS without `Info.plist` entries (NHTSA iOS TLS compliance is **unverified** in docs; Task 7's live run confirms it).
- **Backward compatibility & M2 seams** (Task 2 L47): The slice is well-scoped without over-building; no `switch` over `RunFile` exists in reviewed files outside [RunState.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Models/RunState.swift#L100), and `RunState.schemaVersion` stays `1`. Add `schemaVersion: Int = 1` and `.iso8601` dates to `VehicleRecord` ([SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L228)) for M2 PDF/camera-scan/history and M3 sync. Confirm Plan L18's strict `errorCodes == ["0"]` rule is intended over Design L29's informational-code allowance.
- **Input/edit test gaps** (Task 1 L39; Task 5 L66): Strip whitespace/Unicode dashes *before* clamping `VIN` to 64 chars; test lowercase `"x"` check digit, editing `vinText` after decode (including `SuggestedVIN` `*`/`!` placeholders, **unverified** in vPIC docs), and `TextField` cursor stability under live normalization (**unverified** in Apple docs).
## UX and copy review — Prompt 11 (VS Code Gemini, Neon, 2026-12-19)

## Must Fix (Confusing, Misleading, or Broken UX)

1. **Wrong alert title on list-load failure** — [HomeView.swift:48-52](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/HomeView.swift#L48-L52), [RunViewModels.swift:154](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L154)
   Sharing `errorMessage` displays `"Couldn't load your inspections."` inside an alert titled `"Can't use that video"`, with no next step.
   *Replace:* Use a neutral alert title (`"Couldn't complete that"`) and message `"Couldn't load your inspections. Close and reopen MechView to try again."`

2. **App sounds like it diagnoses the car** — [RunViewModels.swift:345-346,372](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L345-L372), `FailedRun…-failed.png`, `PartialRun…-partial.png`
   `"Find defects"` and `"Analyze video"` imply the AI is diagnosing the vehicle rather than scribing the mechanic's walkaround.
   *Replace:* `"Analyze video"` → `"Write up notes"` (`"Writing up your notes…"`), `"Find defects"` → `"Place arrows"` (`"Placing arrows on photos…"`), `"Draw callouts"` → `"Finish photos"` (`"Finishing photos…"`).

3. **Customer-facing recall lines risk false reassurance or confusion** — [VehicleViewModel.swift:125-126,138-139,182-187](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleViewModel.swift#L125-L187)
   - `"NHTSA lists no recalls for…"` leads with `"no recalls"`, easy for a customer to skim as "this car is clear"; it also uses UK `"recognise"`/`"unrecognised"` while the app uses US `"Analyze"`.
   - `"\(count) model-level recalls listed"` uses jargon (`model-level`) and omits that the recalls aren't VIN-confirmed.
   - `"for this model year"` omits the model name.
   *Replace:*
   - Card (no match): `"No model recalls matched — check the VIN at nhtsa.gov/recalls to be sure."`
   - Sheet (no match): `"No recalls matched for \(name). NHTSA returns empty both when a model has no recalls and when it doesn't recognize the name — check the VIN at nhtsa.gov/recalls."`
   - Card (found): `"\(count) recall(s) listed for this model (not VIN-confirmed)"`
   - Sheet (found): `"Recalls for this year and model — not confirmed for this specific VIN. Check the VIN at nhtsa.gov/recalls."`

4. **Developer jargon and dead-end errors** — [GeminiError.swift:22-46](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Gemini/GeminiError.swift#L22-L46), [NHTSAVehicleProvider.swift:208-215](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Vehicle/NHTSAVehicleProvider.swift#L208-L215), `FailedRun…-failed.png`, `MissingKey…-key-banner.png`
   `HTTP 401/403`, `HTTP 429 after retries`, `AI Studio`, `rate-limiting this key`, `MAX_TOKENS`, `lower thinking level`, `Secrets.xcconfig`, `timeout`, and `HTTP \(status)` are unreadable to a mechanic; `.http`, `.fileFailed`, `.malformedResponse`, `.timedOut`, [ReportView.swift:25-31](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ReportView.swift#L25-L31), and [ProcessingView.swift:25-27](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ProcessingView.swift#L25-L27) give no next step.
   *Replace:*
   - `.missingKey`: `"MechView isn't set up to process videos yet. Contact your shop admin or app support."` (For M1 dev builds, keep the technical detail in a secondary note if needed.)
   - `.unauthorized`: `"Couldn't connect to the report service. Contact support or try again later."`
   - `.quotaExhausted`: `"The report service is busy right now. Wait a minute and try again."`
   - `.http` / `.fileUnavailable` / `.malformedResponse`: `"Couldn't finish the report right now. Check your connection and try again."`
   - `.fileFailed`: `"That video couldn't be processed. Try again or pick a different video."`
   - `.timedOut`: `"The connection timed out. Check your internet and try again."`
   - `.blocked`: `"Couldn't build a report from this video. Try again or record a shorter walkaround."`
   - NHTSA `reason`: `"no internet"` / `"NHTSA didn't respond in time"` / `"NHTSA is unavailable"` / `"couldn't read NHTSA's reply"`; pair with `"Check your connection and try again, or check nhtsa.gov/recalls."`
   - Report/Processing load errors: `"Couldn't open this report/inspection. Go back and try again."`

5. **Contradictory empty states & alarmist partial-run header**
   - `MissingKey…-key-banner.png`, [HomeView.swift:30-35](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/HomeView.swift#L30-L35): Says `"Pick a walkaround video to make a report."` while `"New inspection"` is disabled. *Replace when `!canImport`:* `"Fix the setup issue above to start an inspection."`
   - `PartialRun…-partial.png`, [RunViewModels.swift:349,364](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L349-L364): Red `"Something went wrong"` + duplicate `"Some arrows couldn't be placed."` / `"Some callouts couldn't be drawn. Tap Retry to try again."` *Replace:* Header `"Report ready (some arrows missing)"`; body `"You can open the report now, or try again to place the missing arrows."`
   - `EmptyReport…-empty.png`, [RunViewModels.swift:582](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L582): `"No issues were reported in this inspection."` sounds like a clean bill of health even if audio failed. *Replace:* `"No findings were recorded from this video. If you spoke findings, try a clearer recording."`

6. **Vehicle sheet order buries `"Do Not Drive"` and hides `"Park Outside"`** — `VehicleSheet…-vehicle-card.png`, `VehicleSheet…-vehicle-recalls.png`, [VehicleSheet.swift:99-112,268-308,413-416](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleSheet.swift#L99-L112)
   The VIN field, `"Look up"` button, and 6-row vehicle card (which repeats the VIN) push the red `"Do Not Drive"` recall to the bottom edge; `"NHTSA advises parking outside"` is hidden inside the collapsed disclosure.
   *Fix (layout/ordering):* Compact the decoded card (`"2011 BMW X3"` header + `Trim`/`Engine` below; omit duplicate `VIN` when it matches the field), place `Recalls` higher or tighten vertical spacing, and show a `"Park Outside"` badge next to `"Do Not Drive"` in the collapsed row header.

---

## Suggestions (Plain Language, Consistency, Accessibility & Layout)

- **Remove remaining tech jargon:**
  - [VehicleSheet.swift:69](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleSheet.swift#L69): `"decoded vehicle and its model-level recalls"` → `"vehicle details and recalls for this model."`
  - [VehicleSheet.swift:108](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleSheet.swift#L108): `"Vehicle data: NHTSA vPIC. Recalls: NHTSA."` → `"Vehicle details and recalls from NHTSA (nhtsa.gov)."`
  - [VehicleSheet.swift:272,277](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleSheet.swift#L272-L277), [VehicleViewModel.swift:156](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleViewModel.swift#L156): `"Decoded vehicle"` / `"Unverified decode"` / `"These values…"` → `"Vehicle details"` / `"Unconfirmed vehicle"` / `"NHTSA couldn't confirm this VIN — check these details against the car."`
  - [VehicleViewModel.swift:105](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleViewModel.swift#L105): `"check digit doesn't match"` → `"This VIN may have a typo. Double-check it, or look it up anyway."`
  - [HomeView.swift:65](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/HomeView.swift#L65): `"Gemini quota"` → `"daily service limit"`.
  - [RunViewModels.swift:368](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L368): `"Keep MechView open while it uploads."` stays on screen after upload; change to `"Keep MechView open until the report is ready."`
  - [RunViewModels.swift:592-593](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RunViewModels.swift#L592-L593): `"1 finding couldn't be read…"` → `"1 note from the video couldn't be included. Review the video to be sure nothing was missed."`
  - [ReportView.swift:143,198](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ReportView.swift#L143-L198): `"No arrow for this finding"` → `"Photo shown without an arrow."`; `"Frame showing…"` → `"Photo of…"`.
  - [VehicleSheet.swift:67](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleSheet.swift#L67): `"Saved. Not looked up yet."` → `"VIN saved. Tap below to look up vehicle details."`

- **Consistency:** Standardize on `"Try again"` (replacing `"Retry"` buttons at [ProcessingView.swift:69](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ProcessingView.swift#L69), [VehicleSheet.swift:240](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleSheet.swift#L240)), `"arrows"` (not `"callouts"`), `"Unconfirmed vehicle"` (not `"Unverified vehicle"`/`"Unverified decode"`), contractions (`"couldn't"`), and `"Recalls not checked yet"` vs `"Recalls couldn't be checked"` ([VehicleViewModel.swift:119,128](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleViewModel.swift#L119-L128)). Severity labels (`Urgent`/`Monitor`/`Good`) are already consistent.

- **Accessibility & Contrast:**
  - *Good:* Severity fills and the `"Do Not Drive"` badge show strong visual contrast (`Report…-report-top.png`, `VehicleSheet…-vehicle-card.png`, [SeverityStyle.swift:53-78](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/SeverityStyle.swift#L53-L78)); VINs are spelled out for VoiceOver.
  - *Issues:* [ProcessingView.swift:93-100](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ProcessingView.swift#L93-L100) step icons lack explicit status labels (`done`/`in progress`/`failed`) for VoiceOver *(unverified)*; empty `accessibilityValue` on [VehicleSheet.swift:144](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleSheet.swift#L144) may suppress the placeholder *(unverified)*; [ReportView.swift:112-126](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ReportView.swift#L112-L126) (`CountsHeader`), [ReportView.swift:166-176](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ReportView.swift#L166-L176) (`band`), and [HomeView.swift:152-166](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/HomeView.swift#L152-L166) (`RunRowView`) are horizontal `HStack`s that risk crowding/truncation at Accessibility Dynamic Type sizes *(unverified)*; [VehicleSheet.swift:277](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleSheet.swift#L277) lacks `.fixedSize(horizontal: false, vertical: true)`.

- **Layout (from screenshots):**
  - `Report…-report-top.png` ([ReportView.swift:190](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ReportView.swift#L190)): Uncapped portrait `.scaledToFit()` photo takes ~70% of the screen, pushing the card header and next finding off-screen; cap max height.
  - `EmptyReport…-empty.png` ([ReportView.swift:42,104](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/ReportView.swift#L42)): Uses `24pt` padding vs `16pt` on loaded reports, making the Vehicle card visibly narrower.
  - `VehicleSheet…-vehicle-recalls.png`: The bright blue `"Look up"` button bleeds behind the translucent `"Vehicle"` nav bar when scrolled, reducing header contrast; also ensure `minHeight: 44` on [VehicleSheet.swift:24-28,194-208,377-390](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleSheet.swift#L194-L208) buttons *(HIG 44pt target: unverified)*.
  - [PlaygroundView.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/PlaygroundView.swift): Appropriately hidden dev tool; no copy changes needed.

## M2 slice 1b research — Prompt 12 (VS Code Gemini, Carbon, 2026-12-19)

Ordered by slice-1b impact and risk. Keep pure candidate extraction/ranking in UIKit-free `MechViewKit` ([VIN.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Vehicle/VIN.swift)) and Vision/AVFoundation behind a `Sendable` protocol in `MechView` ([SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L56-L63)).

### 1. Vision Framework on iOS 18+ (Q1)
- **Swift 6 API style:** Use the **iOS 18.0+ Swift-native value-type API** (`DetectBarcodesRequest`, `RecognizeTextRequest`, `ImageRequestHandler`), not legacy `VN*` classes (`VNDetectBarcodesRequest`, `VNRecognizeTextRequest`). These `Sendable` structs use `async throws` and parameter-pack batching: `let (barcodes, texts) = try await ImageRequestHandler(cgImage, orientation: orientation).perform(barcodeReq, textReq)` runs both in one image pass with strongly typed tuple results.
- **Barcodes (`DetectBarcodesRequest`):** Set `symbologies` (`BarcodeSymbology`) to `[.code39, .code39FullASCII, .code128, .dataMatrix, .pdf417, .qr]` (`.code39Checksum` and `.code39FullASCIIChecksum` exist, though automotive Code 39 VINs usually omit mod-43 barcode checksums). Keep the default `DetectBarcodesRequest.Revision` (legacy: `VNDetectBarcodesRequestRevision3`/`Revision4`). Read `BarcodeObservation.payloadString` and `boundingRegion`.
- **OCR (`RecognizeTextRequest`):**
  - `recognitionLevel = .accurate` (`.fast` drops stamped/glare glyphs; use `.fast` only for video pre-filtering).
  - `usesLanguageCorrection = false`: **must be off** so dictionary models do not mutate alphanumeric VINs into words.
  - `customWords`: **ignored** whenever `usesLanguageCorrection == false`.
  - `minimumTextHeightFraction` (renamed from `VNRecognizeTextRequest.minimumTextHeight`, default `0.03125`): set `0.015–0.02`.
  - `recognitionLanguages = [Locale.Language(identifier: "en-US")]`, `automaticallyDetectsLanguage = false`.
- **Confidence & boxes:** `observation.topCandidates(3)` returns `[RecognizedText]` with `string`, `confidence` (`0...1`), line `observation.boundingRegion`, and substring `candidate.boundingBox(for: range) -> RectangleObservation?` (lower-left `(0,0)` origin).
- Docs: https://developer.apple.com/documentation/vision/detectbarcodesrequest, https://developer.apple.com/documentation/vision/barcodesymbology, https://developer.apple.com/documentation/vision/recognizetextrequest, https://developer.apple.com/documentation/vision/recognizedtextobservation, https://developer.apple.com/documentation/vision/recognizedtext, https://developer.apple.com/documentation/vision/imagerequesthandler

### 2. OCR Extraction, Substitutions & Check-Digit Math (Q3)
- **Windowing:** Normalize per [VIN.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Vehicle/VIN.swift#L17-L37) (uppercase; strip invisibles, spaces, dashes) and scan 17-character windows within each line (plus horizontally adjacent tokens on the same baseline—never across unrelated vertical lines).
- **Substitution soundness & false positives:**
  - **`O→0`, `I→1`, `Q→0` before checksum is sound:** `I/O/Q` are illegal in 17-char VINs (49 CFR § 565.13(g)), adding zero false-positive freedom.
  - **`S↔5`, `B↔8`, `Z↔2` before checksum is unsound combinatorially:** all six are legal VIN characters with distinct mod-11 values. One random 17-char string with position 9 in `{0–9, X}` passes mod-11 at **`1/11 ≈ 9.1%`** (**`1/33 ≈ 3.0%`** across uniform 33-char VIN-alphabet strings). Trying `2^k` swaps (`k = 4` → 16 variants) inflates non-VIN false positives to `1 − (10/11)^16 ≈ 78%` and can "repair" a 2-error VIN into a *wrong* valid-checksum VIN.
  - **Rule:** Check `O/I/Q`-mapped `topCandidates(3)` first. Allow at most **one** (`1`-edit) `S/5`, `B/8`, `Z/2` swap only when unmodified candidates fail and structural cues hold (e.g., numeric serial tail, 49 CFR § 565.15(d)(3)), flagging it for mechanic confirmation + NHTSA `ErrorCode == "0"` ([2026-12-19-m2-vehicle-slice1-design.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/superpowers/specs/2026-12-19-m2-vehicle-slice1-design.md#L29)).
- **Jurisdiction:** Mandatory in North America (**49 CFR § 565.15(c)**); optional under **ISO 3779** elsewhere (paywalled ISO 3779 text not browsed: **unverified** directly, confirmed via 49 CFR Part 565).
- Docs: https://www.ecfr.gov/current/title-49/subtitle-B/chapter-V/part-565

### 3. Real VIN Locations, Barcodes & Prefixes (Q2)
- **Door-jamb label (49 CFR Part 567):** Mandates printed VIN text, not barcode symbology. OEMs use **1D Code 39** or **2D Data Matrix** (occasionally **QR**/**Code 128**). Many Code 39/AIAG labels encode **18 characters with a leading `"I"`** (import/data-identifier prefix; unambiguous because `"I"` is banned in VINs) or multi-field payloads. *(Paywalled AIAG B-10/OEM specs: **unverified** in public official docs; strip a leading `"I"` on 18-char payloads or extract valid-checksum 17-char tokens).*
- **Windshield plate (49 CFR § 565.13(e)–(f)):** Stamped/etched text (≥4 mm) behind sloped glass (glare-heavy).
- **Engine bay & documents:** Stamped metal/VECI hood labels; OCR text plus **PDF417**/**Code 128** barcodes on state titles/registrations.
- Docs: https://www.ecfr.gov/current/title-49/subtitle-B/chapter-V/part-567

### 4. Top 5 Shop Risks & Confirmation UX (Q8)
1. **Non-VIN barcodes (tires, parts, dealer tags):** Accept barcode payloads only when a 17-char legal-alphabet token passes `VIN.check == .valid`.
2. **Windshield glare:** Hint *"Door-jamb sticker works best"*; combine `topCandidates(3)` + crop preview.
3. **Damaged stickers:** Run barcode + OCR together (`perform(barcodeReq, textReq)`) so surviving text rescues torn bars and vice versa.
4. **Motion-blurred video:** Read `original.<ext>`, rank ≥2-frame consensus above single-frame hits.
5. **Pre-1981 (<17 chars) or non-US VINs:** If zero `.valid` hits exist, list 17-char `.checksumMismatch` tokens (especially near `"VIN"`) under *"Unverified checksum — confirm manually"*, feeding slice 1's override + editable `VehicleSheet` ([2026-12-19-m2-vehicle-slice1-design.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/superpowers/specs/2026-12-19-m2-vehicle-slice1-design.md#L52-L62)).
- **Multi-candidate UI:** Ranked sheet (Barcode `.valid` → exact OCR `.valid` → 1-edit badged *"Verify characters"* → `.checksumMismatch`) showing monospaced `WMI · VDS · VIS`, cropped `boundingRegion` thumbnail, and source (`Barcode`/`Photo`/`Video 0:04`), pre-filling `VehicleSheet`.

### 5. Getting an Image: PhotosPicker, Orientation & Camera (Q4)
- **`PhotosPicker`:** Use `matching: .images` (includes Live Photos) and `loadTransferable(type: Data.self)` (never `Image.self`, which drops HEIC/EXIF); fall back to `FileRepresentation(importedContentType: .image)` if a Live Photo bundle resists `Data.self`.
- **EXIF orientation:** `UIImage.cgImage` strips rotation. Read `kCGImagePropertyOrientation` via `CGImageSource` (or map `UIImage.imageOrientation` → `CGImagePropertyOrientation`) into `ImageRequestHandler(..., orientation:)`.
- **In-app camera:** Wrap **`UIImagePickerController` (`.camera`)** for one-shot photos—minimal code, system focus/flash (save custom `AVCaptureSession` for M2's bay video camera, [ROADMAP.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/ROADMAP.md#L37)). **`VisionKit` `DataScannerViewController`** is **worth adding later as an optional live scanner** (30 fps barcode+text guidance, avoids shutter blur).
- **Permissions & Simulator:** Add `NSCameraUsageDescription` (*"MechView uses the camera to photograph vehicle VIN labels and record inspection videos."*). In **Simulator**, `UIImagePickerController.isSourceTypeAvailable(.camera)` and `DataScannerViewController.isSupported` return `false` (presenting `.camera` unguarded crashes). Check `AVCaptureDevice.authorizationStatus(for: .video)` too (`isSourceTypeAvailable` stays `true` when denied); on `.denied`/`.restricted`, offer `PhotosPicker`, typing, or `UIApplication.openSettingsURLString`.
- Docs: https://developer.apple.com/documentation/photosui/photospicker, https://developer.apple.com/documentation/imageio/cgimagepropertyorientation, https://developer.apple.com/documentation/uikit/uiimagepickercontroller, https://developer.apple.com/documentation/visionkit/datascannerviewcontroller, https://developer.apple.com/documentation/avfoundation/avcapturedevice/authorizationstatus(for:), https://developer.apple.com/documentation/bundleresources/information-property-list/nscamerausagedescription

### 6. Video Frames & Sharpness Selection (Q5)
- **Extraction:** `AVAssetImageGenerator.images(for:)` at **1–2 fps** on **`original.<ext>`** (never 720p `compressed.mp4`—4 mm VIN glyphs blur below 2 px), `appliesPreferredTrackTransform = true`, `maximumSize = CGSize(width: 2560, height: 2560)`. Unlike Pass 2's `.zero` tolerance ([CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md#L36)), use ~`0.25 s` tolerance to avoid full-GOP seeks.
- **Memory & cancellation:** Process **one `CGImage` sequentially** per `for await` turn so bitmaps release immediately; call `try Task.checkCancellation()`, report `(done, total)`, and exit early on barcode hit or 2-frame consensus.
- **Sharpness trick:** Upfront Laplacian variance (`CIMorphologyGradient`/`vImage`) is overkill; pre-gating frames with `DetectBarcodesRequest` + `.fast` OCR before `.accurate` OCR skips non-text frames faster.
- Docs: https://developer.apple.com/documentation/avfoundation/avassetimagegenerator, https://developer.apple.com/documentation/avfoundation/avassetimagegenerator/images(for:)

### 7. Swift 6 Threading, Timing & Downscaling (Q6)
- **Concurrency:** Run `AVAssetImageGenerator` and `ImageRequestHandler` inside an actor or `nonisolated` async function (add `@concurrent` under Swift 6.2 SE-0461 so synchronous decode work stays off `@MainActor`); pass only `URL`/`Data`/`Sendable` values across actors ([SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md#L63)).
- **A17/A18 timing:** Unpublished by Apple (**unverified** in official docs; empirically ~40–120 ms/frame `.accurate`, ~5–15 ms `.fast`/barcodes — **unverified**).
- **Downscaling:** Cap 48 MP stills at ~2560–3072 px (`CGImageSourceCreateThumbnailAtIndex`, `kCGImageSourceCreateThumbnailWithTransform: true`).
- Docs: https://developer.apple.com/documentation/imageio/1465099-cgimagesourcecreatethumbnailatin

### 8. Privacy, App Store & Logging (Q7)
- **Keys & Manifest:** Only `NSCameraUsageDescription` is required; out-of-process `PhotosPicker` needs **no** `NSPhotoLibraryUsageDescription`. Vision, `PhotosPicker`, and camera APIs require **no** `PrivacyInfo.xcprivacy` `NSPrivacyAccessedAPITypes` entry. Pure on-device OCR is not "collected" on App Privacy labels (NHTSA lookup label treatment: **unverified** pending App Review, [2026-12-19-m2-vehicle-slice1-design.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/superpowers/specs/2026-12-19-m2-vehicle-slice1-design.md#L34)).
- **Logging:** Never persist or log raw OCR transcripts (titles/registrations hold customer PII/plates); keep transcripts ephemeral and write only the confirmed `VIN` to `vehicle.json` ([CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md#L8)).
- Docs: https://developer.apple.com/documentation/bundleresources/privacy-manifest-files/describing-use-of-required-reason-api, https://developer.apple.com/app-store/app-privacy-details/
## M2 slice 1b plan review — Prompt 13 (VS Code Gemini, Carbon, 2026-12-19)

Reviewed [2026-12-19-m2-vin-capture.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/superpowers/plans/2026-12-19-m2-vin-capture.md) against [2026-12-19-m2-vin-capture-design.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/superpowers/specs/2026-12-19-m2-vin-capture-design.md), [CLAUDE.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/CLAUDE.md), and [SPEC.md](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/docs/SPEC.md).

### Bugs / Spec Violations (Must Fix)

1. **[Q2] 18+ char non-VIN barcodes can become Tier-1 certain, and `VIN.init` truncates at 64 chars** — Plan Global Constraints, Task 1 Steps 1 & 3; [VIN.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechViewKit/Sources/MechViewKit/Vehicle/VIN.swift#L13-L37).
   `VIN.check` permits digits `0–9` in every slot, so sliding a 17-char window across an unbroken 18–34 char GS1/part/tracking Code 128 barcode has a `1 - (10/11)^(L-16)` (~17–50%) chance of passing mod-11 as Tier 1 (`barcodeValid`, no badge) and makes 18-char leading-`I` stripping redundant; match delimited alphanumeric tokens (`17` chars, or `18` with leading `I`) rather than mid-token windows (same before joining OCR tokens), and normalise lines without `VIN(raw)`'s `maxStoredLength = 64` clamp (which drops VINs past char 48 in QR URLs/PDF417/long lines; test `>64` chars).

2. **[Q2, Q3, Q7] Early video exit fires on uncertain/invalid repeats, and per-window swap gating breaks ranking/tests** — Plan Task 1 Steps 1 & 3, Task 3.
   Task 3 exits on `seenInFrames >= 2` regardless of tier, so two frames repeating a Tier-3/4 swap or Tier-5 mismatch abort before a later exact/barcode frame; require `tier <= .textValid`. Gate Tier-4 swaps across the full `[RecognizedItem]` batch *after* `O/I/Q` mapping (otherwise `topCandidates(3)` emits bogus swaps beside an exact read and `O/I/Q + 1 swap` fails `.badCharacters`), and test `swapCandidateNeverOutranksAnUnmodifiedValidOne` via `merge(_:)`.

3. **[Q1, Q6] `ReportView.swift` omitted and `RootView` lacks synchronous `RunState`** — Plan File Structure, Tasks 4–5; [RootView.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/RootView.swift#L53-L61), [VehicleViewModel.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleViewModel.swift#L267-L287).
   `RootView` only has `id: UUID` and builds `ReportView`, which owns `VehicleSheet` and loads `RunState` asynchronously; add `ReportView.swift` to Task 5, resolve original video URL/duration asynchronously via `InspectionStore` (verifying `FileManager.fileExists` per Design line 45), and write a stub original file in `vin-scan-ready`.

4. **[Q6] Progress-callback race after `cancel()`, reentrancy contradiction, and `.onDisappear` trap** — Plan Task 4, Task 5 Step 1.
   `VideoVINFinder`'s `@Sendable` `progress` hops asynchronously to `@MainActor` and can overwrite `.idle` with `.searchingVideo` after `cancel()` unless guarded by a `generation` counter. Disable the Scan menu while busy to reconcile Task 4 (*ignore while busy*) with Task 5 (*new scan cancels*), and cancel in `ReportView`'s `.sheet(onDismiss:)` rather than `VehicleSheet.onDisappear` (`.fullScreenCover` camera presentation firing `.onDisappear` on sheet content is **unverified** across iOS 18+ releases).

5. **[Q1, Q4, Q5] Missing `.notDetermined` camera state, intake gaps, and main-thread decode** — Plan Task 4, Task 5 Step 1.
   `CameraAccess` omits `.notDetermined` (presenting `UIImagePickerController` before `AVCaptureDevice.requestAccess(for: .video)` shows a black picker on denial instead of `vehicle.scanCameraDenied`, `Menu` cannot render inline Settings links, and `.camera` requires `.fullScreenCover`). `UIImagePickerController(.camera)` yields `UIImage` (`info[.imageURL]` nil behavior is **unverified**), so `scanPhoto(_ data: Data)` forces 48 MP re-encoding and runs `VINPhotoLoader.load` on `@MainActor` unless offloaded; also move `PhotosPickerItem` loading into `VINScanViewModel` via a `UTType.image` `Transferable` (`Data.self` on Live Photos is **unverified**) so iCloud loads enter `.reading`, support `cancel()`, and sanitize errors.

6. **[Q1, Q2] `VINCandidate.Source.barcode` collides with `.photo`/`.video(seconds:)`, and Tier-5 rules are ambiguous** — Plan Tasks 1, 3–5.
   Passing `.photo` (Task 4) and `.video(seconds:)` (Task 3) either leaves `.barcode` dead or erases video timestamps; keep `Source` as `.photo | .video(seconds:)` and derive `"Barcode"` from `tier == .barcodeValid`. Specify Tier-5 `"VIN"` adjacency across consecutive observations and separate Tier-5's mismatch badge from `needsVerification` (Tiers 3–4).

7. **[Q3] Two-pass Vision, per-frame decode errors, 240-frame off-by-one, and `images(for:)` buffering** — Plan Tasks 2–3; [FrameExtractor.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Media/FrameExtractor.swift#L33-L96).
   Use one `ImageRequestHandler(image, orientation:).perform(barcodeRequest, textRequest)` pass instead of two `request.perform` calls (`recognitionLanguages` takes `[Locale.Language]`; cooperative-thread blocking is **unverified**, so keep `@concurrent`/actor). Pass `orientation: .up` (`appliesPreferredTrackTransform = true` uprights 4K portrait `.mov` frames), skip per-frame `.failure` elements, clamp to `videoTrack.timeRange.end - frameInterval`, cap `times.count <= 240` (`0...240` is 241), and call `generator.cancelAllCGImageGeneration()` on exit (`images(for:)` prefetch bounds and iterator-drop stop timing are **unverified**).

8. **[Q4, Q7] Weak privacy/Vision tests and missing cases** — Plan Tasks 2–5; [VehicleSheet.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/Screens/VehicleSheet.swift#L503).
   Task 4's fake-reader privacy test cannot detect Vision/ImageIO/camera temp files (`UIImagePickerController`/Foundation `tmp/` cleanup is **unverified**—remove any non-nil `info[.imageURL]`), flakes on shared `tmp/` with 2 workers, and omits Design line 47's `vehicle.json` confirmed-VIN-only check. Allow `.disabled` on simulator Vision tests only for Espresso runtime errors (iOS 27 Simulator Espresso parity is **unverified**; CoreImage barcodes need a white quiet zone + nearest-neighbor upscale, and `readItems` needs `Task.checkCancellation()`). Add tests for no-video-track clips (Review Focus #3), Tier 3–5 non-early-exit, `vehicle.scanEmpty`, list clearing, and `.accessibilityElement(children: .contain)` on candidate rows for `vehicle.scanVerifyBadge`.

### Suggestions (Optional)

9. **[Q5] Assert `NSCameraUsageDescription` in `MechViewTests`** — [Config/Info.plist](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/Config/Info.plist#L1-L8), Plan Task 4.
   `Config/Info.plist` is right (Xcode merges `INFOPLIST_FILE` under `GENERATE_INFOPLIST_FILE = YES`); a bundle assertion catches build-setting overrides.

10. **[Q8] Persist a verification hint after picking Tier 3–4 candidates and share video-track bounds** — Plan Tasks 3, 5; [AppEnvironment.swift](file:///Users/delonsampaio/Desktop/VSCode%20Workspaces/MechView/MechView/App/AppEnvironment.swift#L61-L75).
    Nothing is over-built, but clearing candidates on tap hides `"Verify characters"` while `VIN.check == .valid`, risking a VIS swap entering `scope.vehicleId` (M2 history/PDF); keep a one-line warning until edited/looked up, and share `FrameExtractor`'s track-end helper for M2's Draft Editor scrubber.
## Draft Editor design review (VS Code Gemini, Carbon, 2026-12-22)

Adopted into the design: fail closed on unreadable edits or state; load report and revision together; counts recomputed after a retry; redraw on colour change, exact user squares, plain frame when removed; fresh image names with `edits.json` written last; versioned wrapper; square-edit enum; gesture and frame-strip guidance; editable measured value; unsaved-change and rerun guards; 5 s scrub; transcript stays off customer exports. Claims about SwiftUI behaviour were marked unverified and are to be checked on the device.
