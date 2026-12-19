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

## Validation matrix (SPEC §12): not started
