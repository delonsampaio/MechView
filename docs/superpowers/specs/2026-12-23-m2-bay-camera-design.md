# M2: Bay camera (record the walkaround inside MechView)

Status: Gemini review folded in; awaiting owner approval. No app code yet.

## Intent
The mechanic records the walkaround inside MechView, on a screen built for a noisy, dim shop bay, and it goes
straight into analysis. The camera only captures; the mechanic stays the expert and analysis is unchanged.

## Goals
- Flashlight toggle, pause and resume, live microphone level meter (ROADMAP, M2).
- Large one-handed controls, usable with dirty hands.
- Footage already filmed survives a phone call, screen lock, backgrounding, an app kill or a rejected import.
- - Picking an existing video stays available.

## Non-goals
No live AI, live transcription, overlays on the video, photo mode, front camera, zoom controls, filters,
saving to the Photos library, trimming or a playback/review screen.

## Approaches
1. **Own camera screen with AVFoundation (chosen).** Gives flashlight, pause, meter and large controls.
   Much more work and only testable end to end on a real phone.
2. **Apple's `UIImagePickerController` video screen.** Very little work and has a flash control, but no
   pause, no meter and small controls. It only saves the trip to the video picker.
3. Picker with a custom overlay. Rejected: the overlay API cannot pause and fights the built-in controls.

## Screen
```
┌──────────────────────────┐
│          ● 0:42          │
│                          │
│       camera view        │
│                          │
│ Mic ▮▮▮▮▮▯▯▯             │
│   🔦       [ Pause ]     │
└──────────────────────────┘
```
- **Home:** the main bottom button becomes **Record inspection**; **Choose video** sits under it. Where there
  is no camera (simulator), only **Choose video** shows. Record follows the same enable rule as import
  (`canImport`).
- Full screen. Flashlight and the main buttons sit in the bottom thumb zone, at least 56 pt.
  Ready shows **Record** and ✕. Recording shows only **Pause** (and the flashlight). Paused shows **Resume**,
  **Done** and ✕, with "Paused" in words. So a gloved mis-tap cannot end or discard a recording.
- A short haptic marks record, pause and resume.
- Timer counts recorded time only. At 3:00 it turns orange and says "Long video" (no hard stop).
- **Done** joins the recording and goes straight to the Processing screen.
- **✕** closes at once if nothing was filmed; otherwise asks "Discard this recording?".
- Flashlight is off by default; the button is hidden when the camera has no torch.
- The meter moves in the ready state too, so the mic can be checked before recording. No audio level warning
  text in this version.
- The screen does not sleep while the camera screen is open.

## Capture
- Back camera, virtual multi-lens device where present (close-ups switch lens by themselves), opened at the
  1x zoom factor (from `displayVideoZoomFactorMultiplier`; raw 1.0 is the ultra-wide on such devices). 1080p, 30 fps, HEVC, system-default microphone processing.
- The video rotation is taken from `AVCaptureDevice.RotationCoordinator` when Record is first tapped and
  kept for the whole recording, so all stretches join. The preview keeps following the phone.
- **Pause and resume by segments:** each stretch is its own movie file (`AVCaptureMovieFileOutput`, default
  movie fragment interval of 1 s). Pause ends the file; Resume starts the next. Done joins them with
  `AVMutableComposition` and a passthrough export (no re-encode). The join copies the source `preferredTransform`
  (otherwise portrait comes out sideways) and appends each segment at one shared cursor, trimmed to the shorter of
  its audio and video, so sound does not drift. One segment is used as it is.
- A finished-with-error segment is kept when `AVErrorRecordingSuccessfullyFinishedKey` says it is usable.
- Torch changes use `lockForConfiguration()` and check `isTorchAvailable` (the phone can disable it when hot);
  the button follows the device's real state.
- The meter polls `averagePowerLevel` on the movie output's audio channel. No `AVCaptureAudioDataOutput`.

## Not losing footage
- Segments are written to `Application Support/PendingRecording/` (excluded from iCloud backup). The manifest
  records each segment **before** it starts, and the time the recording began.
- Finishing a segment on interruption, and the join on Done, run under a background task.
- An interruption (call, Siri, lock, backgrounding, camera taken away) ends the current segment, keeps it, and
  leaves the screen paused. The flashlight comes back off.
- On launch, or on opening the camera, a leftover recording is offered: **Analyze it** or **Delete it**.
- Done hands the existing import a temporary clone of the joined file (the import deletes what it is given).
  The pending recording is deleted only after the run is created. If the import is rejected (no free space,
  unreadable), the recording stays and is offered again, with wording about the recording, not "pick another".
- A recording is not asked the "long video" question: the timer already warned, and the camera covers the screen
  where that question shows.
- A recording under 1 s is discarded with a message, so it is not offered again and again.
- A segment that cannot be read is skipped, and the mechanic is told part of the recording was lost.
- Before recording, too little free space blocks Record with a message.

## Permissions
Camera and microphone are asked on first use. Add `NSMicrophoneUsageDescription`. If either is refused, the
screen explains which and links to Settings; it never records silently, because the narration is the input.

## Code shape
- The live preview is the one deliberate seam: a main-actor preview view is bound to the session, and the
  `RotationCoordinator` runs on the main actor, sending only the angle to the session queue. Recording delegate
  callbacks are `nonisolated`.
- `BayRecorder` protocol (events: ready, recording, segment finished, interrupted, level) with an AVFoundation
  implementation that confines the capture session to its own queue. AVFoundation objects do not cross
  isolation boundaries; only values (URLs, levels, states) do.
- `@MainActor @Observable` camera view model holding the ready/recording/paused/finishing state machine.
- Segment joiner and pending-recording store as separate small types.
- Meter level mapping (dB to 0...1) is pure, in `MechViewKit`.
- After the join, the existing `importVideo` path runs unchanged.

## Testing
- Unit tests: state machine against a fake recorder (including interruption and double taps), pending store
  (recovery, rejected import keeps the file), joiner with generated clips (duration, orientation, audio).
- UI tests: a fake-camera fixture for the buttons, discard question and recovery offer.
- On the iPhone only (owner): upright video in portrait and landscape, audible narration, flashlight, meter,
  pause/resume joins cleanly, a call and a screen lock during recording, a 3 minute recording.

## Left to the builder
Names, spacing, colours within the existing style, exact free-space threshold, manifest format.
