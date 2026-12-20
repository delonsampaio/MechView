# M2 slice 1b — Get the VIN from a photo or from the walkaround video

Status: DRAFT for owner approval (2026-12-19). Branch `m2-vin-capture`. Nothing is built until approved.
Builds on slice 1 (typed VIN -> NHTSA decode -> recalls, merged to main). Everything here is additive.

## Intent
Typing 17 characters is the biggest friction in the vehicle feature and the main source of typos. The mechanic should be able to (a) take or pick a photo of the VIN, or (b) tap "Find VIN in the walkaround video" and have the app read it from frames of the video already on the phone. A VIN has a built-in check digit, so a misread is caught instead of becoming a wrong car.

## Goals
- On-device only (Apple Vision): the photo, the frames and the recognized text never leave the phone and are never logged or saved. Only the VIN the mechanic confirms is saved (as today, in `vehicle.json`).
- Read both barcodes (door-jamb sticker: Code 39 / Data Matrix, sometimes Code 128 / QR) and printed text (windshield plate, sticker text, documents) in one pass.
- Never put a wrong VIN in front of the mechanic as if it were certain: candidates are ranked, labelled, and checked with the check digit; uncertain ones say "Verify characters".
- Work in the simulator with sample images (photo picker + generated test images), with real camera use verified on the owner's phone.

## Non-goals
Live camera scanner (VisionKit DataScanner: later, optional), license plates (no free source), saving the photo, reading VINs from the narration, anything sent to Gemini, the Technician Draft Editor.

## Anti-goals
Sending the VIN, the photo or the OCR text to any AI service; a silent wrong VIN; storing OCR transcripts (titles and registrations can contain names and plates).

## Verified facts (Gemini research 2026-12-19, API names also confirmed in the installed iOS 27.3 SDK swiftinterface)
- iOS 18+ Swift-native Vision API: `DetectBarcodesRequest` (`symbologies: [BarcodeSymbology]` incl. `.code39`, `.code39FullASCII`, `.code128`, `.dataMatrix`, `.pdf417`, `.qr`), `RecognizeTextRequest` (`recognitionLevel`, `usesLanguageCorrection`, `minimumTextHeightFraction`, `recognitionLanguages`), `RecognizedText` with `string`, `confidence`, `boundingBox(for:)`, observation `topCandidates(_:)`. Requests can run directly with `perform(on: CGImage | URL | Data, orientation:)` (confirmed in the SDK). Both requests can run on one image.
- OCR settings for VINs: `.accurate`, language correction OFF (dictionary models would turn alphanumerics into words), `minimumTextHeightFraction` about 0.015-0.02.
- Check digit rule: mandatory in North America (49 CFR 565), optional elsewhere. `I`, `O`, `Q` are illegal in a 17-character VIN, so mapping `O->0`, `I->1`, `Q->0` is safe. Mapping legal confusables (`S/5`, `B/8`, `Z/2`) is NOT safe: a random 17-character string passes the check digit about 1 time in 11, and several swaps raise false positives a lot. Rule: try the unmodified and the O/I/Q-mapped text first; allow at most ONE legal-character swap, only when nothing else validates, and mark it "Verify characters".
- Door-jamb labels: printed VIN is mandated; the barcode symbology is OEM-specific (1D Code 39 or 2D Data Matrix, sometimes QR/Code 128). Many Code 39 labels encode 18 characters with a leading `I` (data identifier); strip it when the remaining 17 characters validate (the exact prefix rule is in paywalled AIAG specs: unverified, so we validate instead of assuming).
- Image intake: `PhotosPicker` needs no photo-library permission; load `Data` (not `Image`) so HEIC and EXIF survive; pass the EXIF orientation to Vision. In-app camera: wrap `UIImagePickerController(.camera)` for a one-shot photo; it crashes if used unguarded in the simulator (`isSourceTypeAvailable(.camera)` is false there); also check `AVCaptureDevice.authorizationStatus(for: .video)`. Needs `NSCameraUsageDescription` (the app has no camera key today; it must be added to `Config/Info.plist`).
- Video frames: use the ORIGINAL video (`RunFile.original`), not the 720p `compressed.mp4` (4 mm characters blur away), `AVAssetImageGenerator.images(for:)` at about 1 frame per second, `appliesPreferredTrackTransform = true`, `maximumSize` about 2560, tolerance about 0.25 s (no need for zero tolerance here), one frame at a time, cancellable, progress reported, stop early on a valid barcode hit or the same valid VIN in two frames.
- Privacy: only the camera key is needed; no privacy-manifest entry for Vision/PhotosPicker; never persist OCR transcripts.
- Unverified (per Gemini): exact A17/A18 timing (we measure on the phone), App Review's view of VINs in the nutrition label.

## Approaches considered
1. **Photo + video-frame reading, all on device with Vision (recommended).** One reader, two inputs. Private, free, offline, testable.
2. Live DataScanner only. Nice feel but needs a physical phone for every test and cannot read the video. Kept as a later optional mode.
3. Let Gemini read the VIN from the video (Pass 1). Rejected: it puts the VIN into an AI request (against the rule), is not checksum-guarded, and is not offline.
Decision requested: approach 1.

## Design
**MechViewKit (pure, UIKit-free, fully unit-tested):**
- `VINCandidateExtractor`: input is a list of recognized items (`kind` = barcode payload or text line, `text`, `confidence`, optional source label); output is ranked `VINCandidate`s (`vin`, `tier`, `source`, `confidence`, `seenInFrames`). Steps: normalise like `VIN` (strip invisibles/spaces/dashes, uppercase); barcode payloads: try the whole payload, then strip a leading `I` on an 18-character payload, then 17-character windows, and accept ONLY candidates with `VIN.check == .valid` (rejects tire/part/dealer barcodes); text lines: delimited tokens of exactly 17 characters (or 18 with a leading `I`), plus adjacent tokens on the same line only when the join is exactly 17 characters (never a window sliding across an unbroken string); tiers in order: (1) barcode `.valid`, (2) text `.valid` exact, (3) `.valid` only after `O/I/Q` mapping ("Verify characters"), (4) `.valid` only after ONE `S/5`, `B/8` or `Z/2` swap ("Verify characters", lowest valid tier), (5) 17-character `.checksumMismatch` tokens that sit next to the word "VIN" (only when no valid or one-swap read exists in the same batch) ("Checksum doesn't match: confirm manually", for non-US cars). Deduplicate, merge counts across frames (a VIN seen in two or more frames ranks above single-frame hits at the same tier), cap the list (e.g. 5).
- `VINCandidate.Source`: `.photo`, `.video(seconds: Double)` (the "Barcode" label is derived from the tier). Candidates are found in delimited tokens of exactly 17 characters (or 18 with a leading `I`), never by sliding a window across an unbroken string (that would let a random part number pass the check digit).
**App (`MechView`):**
- `VINReading` protocol (`Sendable`): `func candidates(in image: CGImage, orientation: CGImagePropertyOrientation) async throws -> [RecognizedItem]` implemented by `VisionVINReader` (barcode + text in one pass, language correction off, `topCandidates(3)`; runs off the main actor).
- `VideoVINFinder`: walks the original video at about 1 fps with `AVAssetImageGenerator.images(for:)`, sequentially, with progress `(done, total)`, cancellation, and early exit on a valid barcode hit or two-frame consensus; works behind a protocol so tests use a fake.
- Photo intake: `PhotosPicker` (loads `Data`, reads EXIF orientation, downscales to about 3072 px with `CGImageSourceCreateThumbnailAtIndex`) and a camera wrapper (`UIImagePickerController`, hidden when the camera is unavailable, denied-permission message with a Settings link). Camera key added to `Config/Info.plist`: "MechView uses the camera to photograph vehicle VIN labels and record inspection videos."
- UI in the vehicle sheet: a "Scan VIN" menu with "Take a photo of the VIN", "Choose a photo", "Find VIN in the walkaround video" (shown only when the report's original video exists), then a ranked candidate list: monospaced VIN grouped as WMI · VDS · VIS, a source line ("Barcode", "Photo", "Video 0:04"), a "Verify characters" badge where needed, a cropped thumbnail only if cheap. Tapping a candidate fills the VIN field (and, for "Verify characters" / checksum candidates, a short note stays under the field until it is edited or looked up); the mechanic still taps Look up (the existing flow, check, override and NHTSA decode are unchanged). Empty result: "Couldn't read a VIN. The door-jamb sticker works best: take a close photo, or type it." with the typed field still there. A "Searching video… N of M frames" row with Cancel.
- Nothing is persisted except the confirmed VIN: the image, frames and recognized text stay in memory and are dropped when the sheet closes; no logging of recognized text; error text has no VIN.
**Tests:** extractor unit tests (barcode payload with leading I, 18-char payloads, non-VIN barcodes rejected, O/I/Q mapping, single-swap rule, no multi-swap, checksum-mismatch tier, multi-line, dedupe/consensus ranking, empty); reader tests that render a VIN as text and as Code 128 / PDF417 / QR barcodes with CoreGraphics/CoreImage generators and run the REAL Vision reader in the simulator (Code 39 and Data Matrix have no CoreImage generator, so those are verified with real photos on the owner's phone); a generated test video with the VIN rendered into some frames for `VideoVINFinder`; view-model tests with fakes (cancel, progress, no-result message, candidate tap fills the field, camera-unavailable and denied paths); a privacy test that a scan leaves no files behind and that the saved `vehicle.json` holds only the confirmed VIN; a UI test fixture with canned candidates.

## Risks and handling
Windshield glare (hint toward the door-jamb sticker; top-3 OCR candidates), damaged stickers (barcode and text run together), motion blur in video (original file, consensus ranking), pre-1981 or non-US VINs (checksum-mismatch tier plus the existing override), non-VIN barcodes (accepted only when they contain a valid VIN), OCR false positives (check digit + at most one legal-character swap, always labelled), simulator has no camera (picker and generated images cover tests).

## Left to the builder
File and type names, SwiftUI composition, exact copy within the rules above (US English, plain language), thumbnail cropping if it proves cheap, frame-rate tuning after measuring on the phone.

## Open items for the owner
Approve approach 1 and the design. My calls (change any): the mechanic still taps Look up after choosing a candidate; the photo is never saved; the live scanner and license plates are not part of this slice; "Find VIN in video" lives in the vehicle sheet.
