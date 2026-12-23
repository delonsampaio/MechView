# Bay Camera Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans. Steps use checkbox syntax.

**Goal:** Record the walkaround inside MechView and send it into the existing analysis.

**Architecture:** A `BayRecorder` protocol (AVFoundation actor, or a fake) records one movie file per stretch into a
pending-recording folder. A `@MainActor` view model runs the state machine, joins the stretches on Done and hands the
file to `HomeViewModel.importRecording`.

**Tech Stack:** Swift 6, SwiftUI, AVFoundation, Swift Testing, XCTest UI tests. No third-party code.

**Spec:** `docs/superpowers/specs/2026-12-23-m2-bay-camera-design.md`

## Global Constraints
- iOS 18.0+, strict concurrency; AVFoundation objects stay inside the recorder and preview seam.
- 1080p, 30 fps, HEVC, 1x zoom; movie fragment interval 1 s; controls at least 56 pt.
- Existing `importVideo` behavior unchanged. Never commit `project.pbxproj`. No push or merge.

## Review Focus
- Double taps on Record/Pause/Done never start two files or import twice.
- An interruption during the pause or join keeps every finished stretch.
- A rejected import keeps the recording; a started one deletes it.
- Leaving the camera screen stops the session and releases the screen-awake hold.
- A leftover whose files are unreadable can still be deleted.

---

### Task 1: Meter level, pending store, joiner
**Files:** Create `MechViewKit/Sources/MechViewKit/Support/MicLevel.swift`, `MechView/Camera/PendingRecordingStore.swift`,
`MechView/Camera/SegmentJoiner.swift`; Test `MechViewKit/Tests/MechViewKitTests/MicLevelTests.swift`, `MechViewTests/BayCameraStorageTests.swift`.
**Produces:**
- `MicLevel.fraction(decibels: Double) -> Double` (-50 dB or lower, or non-finite → 0; 0 dB → 1).
- `struct PendingRecordingStore: Sendable { init(directory: URL); func newSegmentURL(now: Date) throws -> URL; var segments: [URL]; var hasRecording: Bool; var startedAt: Date?; var joinedURL: URL; func discard() }`
- `enum SegmentJoiner { static func join(_ segments: [URL], to output: URL) async throws -> (url: URL, skipped: Int) }`
- [ ] Failing tests (level mapping; manifest written before the file exists; empty files ignored; discard; join of two
  portrait clips keeps transform and sums durations; audio longer than video is trimmed; unreadable segment skipped;
  none readable throws), see them fail, implement, pass, commit.

### Task 2: Import a recording
**Files:** Modify `MechView/Screens/RunViewModels.swift`; Test `MechViewTests/BayCameraStorageTests.swift`.
**Produces:** `HomeViewModel.importRecording(_ recording: URL) async -> ImportOutcome` — imports a temporary clone, never
deletes `recording`, never asks the long-video question, never sets `errorMessage`.
- [ ] Failing tests (long clip starts a run; no space → `.failed`, file kept; success keeps the original file), implement, pass, commit.

### Task 3: Recorder protocol and view model
**Files:** Create `MechView/Camera/BayRecorder.swift`, `MechView/Camera/BayCameraViewModel.swift`; Test `MechViewTests/BayCameraViewModelTests.swift`.
**Produces:**
- `protocol BayRecorder: Sendable { func prepare() async -> RecorderReadiness; func startSegment(to: URL) async throws; func finishSegment() async -> Bool; func setTorch(_: Bool) async; func reading() async -> RecorderReading; func shutdown() async; var interruptions: AsyncStream<Void> { get } }`
- `enum RecorderReadiness { ready, cameraDenied, microphoneDenied, unavailable }`, `struct RecorderReading { decibels, torchOn, torchAvailable }`
- `BayCameraViewModel` with `State { starting, recover, ready, recording, paused, finishing, blocked(String) }`, and
  `open() record() pause() resume() done() discard() analyzeRecovered() deleteRecovered() interrupted() toggleTorch() tick() close()`,
  `elapsed`, `isLong` (≥180 s), `message`, `startedRun: UUID?`.
- [ ] Failing tests for each Review Focus line plus: record→pause→resume→done imports one joined file; under 1 s is
  discarded; too little space (< 500 MB) blocks Record; denied mic is blocked; open with a leftover is `.recover`.
  Implement, pass, commit.

### Task 4: AVFoundation recorder and preview
**Files:** Create `MechView/Camera/CaptureBayRecorder.swift`; Modify `Config/Info.plist` (`NSMicrophoneUsageDescription`).
- [ ] Actor on its own dispatch queue; one delegate per segment; usable on `AVErrorRecordingSuccessfullyFinishedKey`;
  rotation locked from `RotationCoordinator` at the first segment; torch behind `lockForConfiguration` and
  `isTorchAvailable`; meter from the movie output's audio channel. Build, commit. Verified on the iPhone only.

### Task 5: Screen, Home buttons, fixtures
**Files:** Create `MechView/Screens/BayCameraView.swift`, `MechView/Camera/FixtureBayRecorder.swift`; Modify
`HomeView.swift`, `RootView.swift`, `AppEnvironment.swift`, `UITestFixtures.swift`, `CLAUDE.md`, `docs/ROADMAP.md`; Test `MechViewUITests/UITests.swift`.
**Produces:** ids `home.record`, `home.newInspection` (Choose video), `home.pendingRecording`, `camera.record|pause|resume|done|close|torch|meter|timer|analyze|delete`.
Fixtures `camera-ready`, `camera-leftover`.
- [ ] Failing UI tests (Record→Pause shows Resume and Done, no Done or ✕ while recording; ✕ asks before discarding;
  leftover row offers Analyze it and Delete it), implement, pass the whole UI suite and camera unit suites, commit.
