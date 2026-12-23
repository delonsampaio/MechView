# MechView — Validation log

Results of real runs against the live Gemini API. Never put keys, raw request headers or customer data here.

## 2026-12-18 — first live smoke test (Task 11, controller run)

Clip: synthetic, `TestVideos/synthetic-brake.mp4` (gitignored). 1080×1920 portrait H.264 + AAC, 10.9 s. Video is a grey frame with a red rectangle at pixels (x 300, y 800, 480×260); audio is macOS `say` (voice Samantha) narrating: "front left brake pad … inner pad against the rotor … measures two millimeters … metal on metal soon … needs to be replaced right away."
Run: `LiveSmokeTests` through `xcodebuild test` on the iPhone 17 Pro iOS 27 simulator, default `GeminiRunConfig` (model `gemini-4-hydrogen`, fps 1.0, Pass 1 thinking medium, Pass 2 thinking low, no temperature).

| Check | Result |
|---|---|
| Key accepted, `gemini-4-hydrogen` accepted with `thinkingLevel` config | yes |
| Files API finalize call WITHOUT the key header accepted | yes (upload succeeded) |
| Stages | compressed 2.7 s → uploaded 9.4 s → pass1Done 15.1 s → pass2Done/rendered 18.5 s (a first run took 22.3 s) |
| Pass 1 findings | 1: "Front left brake pad", red, safety, `t = 5.0`, measured "2 millimeters", summary quotes the 3 mm threshold correctly, no invented extras |
| Pass 2 box (`box_2d`, y first) | `[417, 278, 552, 722]` → pixels x 300–780, y 800–1060 on 1080×1920: matches the red rectangle exactly |
| Portrait orientation survived export and extraction | yes (box maps correctly on the upright frame) |
| Arrow drawing | not exercised: the live test uses a pass-through `Annotating`; the real renderer is Task 12 |

Notes
- `measured_value` came back as "2 millimeters" (spoken form), not "2 mm". Acceptable; the customer summary is clean.
- Free-tier vs paid-tier: the key belongs to the owner's credit-backed project (see memory), so the paid-tier terms are expected to apply. Not independently verified from the API.
- Not yet tested live: real iPhone HEVC footage, audio preserved through the composition fallback, 4K sources, long clips, `fps` 2.0, temperature behaviour on Hydrogen, timestamp drift on real narration, `List models` output.

## 2026-12-19 — first on-device run (owner's iPhone, 5 AI-generated clips, screenshots only)

Clips: Veo-generated test videos with scripted narration (prompts and answer key in `docs/GEMINI_PROMPTS.md`, Prompt 7), imported through the app on the owner's iPhone. Evidence: 12 report screenshots from the owner. Not captured: stage timings, raw Pass 1/Pass 2 JSON (needs the Xcode "Download Container" step), fps 1.0 vs 2.0 comparison, real iPhone-recorded footage, a clip over 2 minutes.

| Clip | Expected | Result in app | Verdict |
|---|---|---|---|
| 1 quiet portrait | Red brake pad FL 2 mm; Green tire 8/32; battery 11.6 V | Red "Front left brake pads, 2 millimeters"; Red "Battery, 11.6 volts"; Green "Front left tire tread, 8/32nds" | Pass. The answer key said Yellow for the battery; SPEC §8 says red below 12.0 V, so Red is correct (the key was wrong). |
| 2 noisy, mumbled | Red axle-seal leak; Red tire bulge | Red "Rear right axle seal" (oil on brake explained); Red "Front right tire" (sidewall bulge, replace) | Pass. Both spoken findings captured despite noise. |
| 3 landscape, fast pan, small target | Yellow bushing; Yellow hose leak | Yellow "Front left control arm bushing"; Yellow "Upper radiator hose" (leak at clamp) | Pass. Boxes sit tightly on the cracked bushing and on the clamp. |
| 4 mixed | DTC P0301; belt cracking; wipers+headlights fine; rear pads 7 mm fine | Yellow "Check engine light / Cylinder 1 misfire" (P0301 in summary and transcript); Yellow "Serpentine belt"; Green "Wipers and headlights"; Green "Rear brake pads, 7 millimeters" | Pass. Wipers and headlights came back as one finding with the box on the headlight only. |
| 5 low light, "all fine" | No findings or only named greens | 0 Urgent, 0 Monitor, 2 Good: "Tires", "Brakes" (both named in the narration) | Pass. Nothing invented. |

Pass criteria (SPEC §12), judged from the screenshots:
- All spoken findings captured: yes (13 of 13).
- No invented findings: yes.
- Severity matches thresholds: yes (2 mm Red, 7 mm Green, 8/32 Green, 11.6 V Red).
- Arrows on the right part: 13 of 13 on target by eye (>= 90 % required).
- Nothing rotated: yes. All frames upright.

Observations (not bugs, for the final review):
- Boxes around tires/wheels are tall and run off the bottom edge of the frame; the outline's bottom edge is then not visible. Readable, but a "tight box" nudge in the Pass 2 prompt may help.
- The arrowhead now touches the box outline (outline moved outside the box in Task 15a); it still reads clearly.
- Customer summaries mention thresholds ("above the 5/32nds threshold"); owner to decide whether that wording suits customers.
- Xcode console output from the run was iOS system noise (pointer, LaunchServices, XPC, UIKit conversion messages); "Debug session ended with code 9: killed" is the app being stopped. No app errors, no key in the log.

## 2026-12-19 — real iPhone clip (copied from the phone with `xcrun devicectl`)

Clip: 25.4 s portrait 4K (3840×2160 with -90° rotation) .mov recorded on the owner's iPhone, 53 MB. The owner narrated defects that were NOT real (flat tire with a nail, cracked rear glass, fogged taillight) as a test of the app, so the frames are not expected to show a flat tire or a crack.

| Check | Result |
|---|---|
| Export of 4K portrait source | 1280×720 coded with -90° rotation (displays 720×1280 upright); frames extracted upright (899×1600) |
| Spoken findings | 3 of 3 captured (rear left tire, rear glass, right rear taillight), all Red/safety, transcripts match the narration |
| Invented findings | none |
| Pass 1 call time | 9.9 s for the 25 s clip (`gemini-4-hydrogen`, fps 1.0, thinking medium) |
| Timestamps | whole seconds only (4, 15, 20): consistent with ~1 FPS sampling |
| Pass 2 boxes | taillight: tight and correct; tire: whole tire; rear glass: whole frame (no visible defect to find) |

Notes: the narrated defects were fictional, so on-target arrows cannot be judged for the tire and glass; the app reported what was said. Timestamp drift against a REAL defect is still untested (the 2-minute real-defect clip will tell).

## 2026-12-19 — real iPhone walkaround, 90.7 s (copied from the phone with `xcrun devicectl`)

Clip: 90.7 s (the owner remembered it as 2+ min) portrait 4K .mov, 174 MB, recorded on the owner's iPhone around a real car. Most of the narrated defects were made up by the owner as a test; real marks (scratches, rust spots, road tar) were also present.

| Check | Result |
|---|---|
| Export | 4K portrait -> 1280×720 H.264 at ~10 Mbps with -90° rotation, 120 MB; frames upright |
| Stage timings | saved at 13:09:27; compressed 13:09:41 (14 s); uploaded 13:09:46 (about 5 s for 120 MB on Wi-Fi); Pass 1 call 20.8 s, done 13:10:17; Pass 2 (11 frames, concurrency 2) and render done 13:10:38. About 71 s end to end for a 90 s clip |
| Findings | 11, none dropped: 1 Red (front right tire bulge), 7 Yellow (cracked rear glass, rear door not closing fully, 5 scratch/rust/tar items), 3 Green (headlight "a little faded", brakes "a little rusted but fine", rear quarter window "seems fine even though the customer said it was leaking air") |
| Invented findings | none: every finding has a matching narrated sentence in `tech_transcript` |
| Timestamps | half-second values appeared (15.5, 48.5, 70.5, 77.5, 86.5) |
| Pass 2 boxes | 10 of 11 placed. Thin boxes on the scratches (e.g. rear bumper mark), a box on the door gap, a tire box that runs off the right edge. Rear windshield: the model returned `found: false` (no crack is visible in the frame) and the app drew no arrow and kept the finding |
| Arrow on a real mark | rear bumper mark: tiny box on the mark, arrow clear; door gap: box on the gap |

Observations (not bugs): cosmetic "little scratch" items come back Yellow/maintenance, so seven Yellow items crowd the report (the system instruction says severity follows the mechanic's words when no threshold applies; a prompt tweak for cosmetic-only items is an owner decision). The honest `found: false` on the glass is the behaviour we want when the narrated defect is not visible.

## Validation matrix (SPEC §12): first pass done, details above. Still open: real iPhone-recorded clips, fps 1.0 vs 2.0, timings and raw JSON from the container, a clip over 2 minutes.

## 2026-12-19 — M2 slice 1 (vehicle on the report): live NHTSA check of the real provider

Run by the controller with a throwaway executable that links the real `MechViewKit` `NHTSAVehicleProvider` over `URLSessionTransport` (ephemeral session, 15 s timeout). Public sample VINs only; no customer data.

| VIN | VIN check | Decode | Recalls |
|---|---|---|---|
| `1HGCM82633A004352` (public sample) | valid | 2003 HONDA Accord EX-V6, 6 cyl 3.0 L 240 hp Gasoline, `ErrorCode` "0" => trusted | `.checked`, 24 recalls for 2003 HONDA ACCORD (catalog name matched exactly), first campaign 19V182000 (air bags), date parsed 2019-03-06 |
| `5UXWX7C5*BA` + modelyear 2011 (vPIC doc example) | partial (wrong length) | 2011 BMW X3 xDrive35i, `ErrorCode` "6" => untrusted (shown as unverified) | `.checked`, 4 recalls: X3 is missing from the 2011 BMW recall catalog, so the direct lookup with the vPIC name found them |
| `12345` (garbage) | wrong length | Make "SHERMAN + REILLY", `ErrorCode` "6,8,11", empty year and model => untrusted | `.notChecked("missing year, make or model")`, no recall lookup |

Also confirmed live: the `*` wildcard encoded as `%2A` is accepted by vPIC; a non-matching model on recallsByVehicle returns HTTP 400 with an empty `results` body; the recall-catalog endpoint lists duplicate model names. App-level checks: UI test `vehicle-ready` fixture (screenshot reviewed), 10 UI tests pass, Release build contains no fixture symbols.

Not yet checked: a real VIN from the owner's own vehicle, camera VIN scanning (slice 1b), Dynamic Type at accessibility sizes and VoiceOver on the vehicle sheet.

## 2026-12-19 — M2 slice 1b (VIN from a photo or the walkaround video): simulator results and phone checklist

Built and reviewed on branch `m2-vin-capture` (design `docs/superpowers/specs/2026-12-19-m2-vin-capture-design.md`). Simulator evidence: package 329+ tests (extractor), app unit tests 248, UI tests 15, Release build has no fixture symbols.

| Area | Simulator result |
|---|---|
| Printed-text reading (real Vision on generated images) | works: a rendered VIN line and an upside-down image are read |
| Barcode reading (Code 128, PDF417, QR) | NOT testable here: in the iOS 27 simulator every `DetectBarcodesRequest` throws "Failed to create barcode detector" (the same generated images decode on macOS Vision). Four tests are `.disabled` with that message. The reader falls back to text-only and logs one fixed fault line in that case |
| Code 39 and Data Matrix (door-jamb stickers) | no CoreImage generator: phone only |
| Video search | tested with generated videos (text in some frames, rotation metadata, 3600 s step cap <= 240 frames, cancellation, early-exit rules); one frame decoded at a time |
| Camera, permission prompt, Settings link, system photo picker | not testable in the simulator |

**Phone checklist (owner):**
1. Door-jamb sticker: take a close photo with "Take a photo of the VIN" (accept the camera permission prompt). Expect a "Barcode" candidate at the top.
2. Windshield-base plate through the glass (glare): expect a "Photo" candidate, possibly with "Verify characters".
3. "Choose a photo" with a VIN photo from the Photos library (also try a HEIC / Live Photo).
4. "Find VIN in the walkaround video" on a report whose clip shows the sticker or plate for a couple of seconds.
5. Deny the camera permission in Settings, reopen the sheet: expect the message with the Settings link.
6. Look at the new rows in Dark Mode and at a large text size (Settings > Accessibility > Display & Text Size > Larger Text).
7. In Console (Mac, filter `VINReader`), check you do NOT see "Barcode detector unavailable; reading text only." during a sticker photo: if you do, barcode reading is broken on the phone and I need to know.
8. Tell me the outcomes without pasting any VIN.

## M2 slice 1b: owner phone results (2026-12-20)
- Plate photo: VIN found. Door-jamb sticker photo: VIN found. Door-jamb sticker in a walkaround clip: VIN found.
- Plate in a walkaround clip (plate in view about 1-2 s, at the start): MISSED with 1 frame/s sampling.
- Diagnosis (clip copied to the Mac, Vision run frame by frame, counts only, no VIN printed): in most frames Vision read the VIN with 1-3 extra letters attached (token of 18-21 characters, no space), which the exact-17 token rule rejects. Clean 17-character reads existed only between about 1.2 s and 1.8 s, which 0/1/2 s sampling stepped over. The 2560 px frame cap was not the cause (same reads at 2560 and at full 4K).
- Fix: sample every 0.25 s in the first and last 3 s, every 0.5 s in between, still capped at 240 frames (VideoVINFinder.sampleTimes). The plate appears as a "Verify characters" candidate because Vision reads 0 as O.
- Not built, parked: trimming up to 3 stray characters from the ends of a long token when the remaining 17 pass the check digit (would be "Verify characters" only). Revisit if the plate still fails on the phone.
- Owner retest after the fix (same day): barcode read fine from a photo and from video, and the Console log (filter excluded, full paste reviewed) had no "Barcode detector unavailable" line, so barcode detection works on the real phone. The plate VIN now comes out of the video.
- Console paste otherwise showed only system noise (UIKit layout/animation warnings, XPC/LaunchServices messages) plus one `api.nhtsa.gov` connection that was dropped mid-handshake (QUIC fallback / cancelled flow); no app error text.
- Owner phone checks, rest of the list (2026-12-20): the plate photo already had glare and still read; a library photo that was a Live Photo read fine; camera permission flow worked (allow path; the denied-message path was not separately reported); Dark Mode text looks fine. Large-text (accessibility size) check not reported.

## M2: automatic VIN search (branch m2-auto-vin), phone checklist
1. Record or import a walkaround that shows the VIN plate or sticker for a couple of seconds; let the run finish and open its report straight from the Processing screen. Expect the vehicle card to show "Searching the video for a VIN..." and then "VIN found in video. Tap to review."
2. Tap that line: the vehicle sheet opens with the candidates already listed. Pick one, tap Look up as usual. The line goes away once you pick or a VIN is saved.
3. Go back to Home and open the same report again: no new search starts (the manual Scan VIN > Find VIN in video still works).
4. A report that already has a saved VIN never shows the line.
5. Leave the report while the line says "Searching": nothing keeps running (no battery drain, no result appears later).
6. A clip with no VIN in it: no line and no message at all.

### First phone try (2026-12-21): no search started
A finished run opened its report but never searched. Cause (reproduced in the simulator with the new `run-finishes` fixture, traced with temporary file logging that was removed): the set of just-finished runs lived in `RootView` `@State`. The closure that records a finished run and the navigation destination that builds the report did not see the same set, so the report was built with "fresh" false and the one-time search never started. Fix: the set is now a shared object (`FreshRuns`, held by `AppEnvironment`). The unit tests could not see this; the new UI test `testAFinishedRunSearchesItsVideoWhenTheReportOpens` finishes a run on the Processing screen, expects the "VIN found in video" line on the opened report, and expects no search when the same report is opened again from Home. Steps 1 to 6 above still need a phone retest.

## M2: auto-load of a clean VIN from the video (branch m2-auto-vin-fix), phone checklist
Owner approved 2026-12-21 (reverses the earlier "never auto-fill / auto look-up" rule for clean reads only).
Rule: the video gave exactly one VIN that passes its check digit as read (barcode, text with no letter changes, or text where only O/I/Q became a digit and the model-year character, position 10, is one a VIN can have: not I, O, Q, U, Z or 0), and no other read except plain check-digit guesses disagrees. Swapped-letter reads always wait for the mechanic. Then the report fills the VIN and looks it up (NHTSA) as if typed, and the card says "VIN read from the video. Check it against the car."
1. A clip that shows one clean plate or barcode: after the run finishes, the vehicle card fills in by itself (make, model, year, recalls) with the "read from the video" note.
2. A clip where the only read needs checking (swapped letters, or a check digit that does not match): no look-up; the card says "A VIN was found in the video but needs checking. Tap to review."
3. A clip with two different clean VINs, or a clean one beside a swapped read: no look-up; "VIN found in video. Tap to review."
4. Type or save a VIN yourself first, or open the report from Home: nothing is loaded over it.
5. If the look-up cannot reach NHTSA (airplane mode): the VIN stays in the card with the usual "couldn't check" state and Retry.
6. If the loaded car is wrong: open "View or edit vehicle", pick another candidate or type the right VIN.
Automated: unit tests for the rule (AutomaticVINSearchTests), UI tests `testAFinishedRunLoadsOneCleanVINByItself` and `testAFinishedRunWithAVINThatNeedsCheckingSaysSo` (fixtures run-finishes-clean, run-finishes-check).

### First phone try of the auto-load (2026-12-21): found but not looked up
The plate in the owner's clip is read only as `textValidAfterOIQMapping` (checked with the harness on the phone's own copy of the clip: three consecutive samples at 1.2 to 1.8 s, nothing else). The first version of the rule counted only barcode and plain-text reads as clean, so this plate went to "needs checking". The rule now also accepts an O/I/Q-mapped read seen in two or more frames (letters O, I and Q never occur in a VIN, so the mapping is forced, and the check digit still has to pass).

### Second phone try (2026-12-21): still "check characters"
The two-frame rule failed on the phone: the same clip gives the same plate read in 3 frames in the simulator but in only 1 frame on the phone (checked by running the search test on the phone itself against the app's saved copy of the clip). A frame count is therefore not a reliable guard. The rule now uses the VIN's own structure instead: an O/I/Q-mapped read must have a possible model-year character (ISO 3779 position 10), and the check digit must pass. On the phone, with the real clip, the read is now loadable. The Home screen also shows "Version 1.0 (1) built <date, time>" so an install can be told apart from an older one.


## Report photo viewer: phone checks
- [ ] Tap a photo: it opens full screen; the close button returns to the same place in the report.
- [ ] Pinch and double-tap zoom; panning while zoomed moves the picture and does not turn the page.
- [ ] Swipe between findings (when not zoomed).
- [ ] A second or so after opening, the photo gets sharper without zoom or position jumping (4K video).
- [ ] Arrow off and on, before and after the sharper frame arrives.
- [ ] A portrait video's photo is upright.

## Draft Editor stage 1: phone checks
- [ ] Edit the summary and part name, Save: the card shows them with an "Edited" mark, also after closing and reopening the app.
- [ ] Change the colour: the card moves to its group, the counts change, the arrow takes the new colour, and the Home list matches.
- [ ] Clear the measured value: the "Measured" line goes away.
- [ ] Remove a finding, then restore it from "Removed (n)".
- [ ] Reset to original brings back the AI's text.
- [ ] With unsaved changes, swiping the sheet down does not close it.
- [ ] Prompt Playground warns before re-running an edited report.

## Draft Editor stage 2: phone checks
- [ ] Edit, then "Move square or change frame": the square opens where it is on the report; Done without touching changes nothing.
- [ ] Drag the square and each corner; small squares and corners at the photo's edge can still be grabbed.
- [ ] Pick frames from the strip (real video): the photo follows, upright, and the square stays put.
- [ ] Save: the report and full-screen photo show the new frame with the square exactly where it was put.
- [ ] Remove the square, save; add it again; Reset to original brings back the AI's picture.
