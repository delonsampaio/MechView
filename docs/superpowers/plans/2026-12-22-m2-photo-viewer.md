# Report Photo Viewer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Full-screen zoomable report photos with an arrow toggle, swiping between findings, and a full-resolution re-read from the original video.

**Architecture:** A `@MainActor @Observable` `PhotoViewerModel` decides which picture each page shows. A UIScrollView wrapper does zoom. The sharper frame comes from `FrameExtractor` with no size limit, annotated by the existing `AnnotatedImageRenderer`.

**Tech Stack:** Swift 6, SwiftUI, UIKit (UIScrollView), AVFoundation, Swift Testing, XCTest UI tests.

**Spec:** `docs/superpowers/specs/2026-12-22-m2-photo-viewer-design.md`

## Global Constraints
- Swift 6 strict concurrency; zero third-party SDKs; no network; US English.
- Nothing written to disk by the viewer.
- Existing accessibility identifiers unchanged.
- Pipeline frame extraction stays at a 1600 px long edge and JPEG 0.85.
- One xcodebuild at a time (CLAUDE.md test hygiene). Never commit `project.pbxproj`.

## Review Focus
- Swiping away while a re-read is running: the late frame must not be kept (Task 2).
- Arrow toggled before the sharp frame arrives: the choice holds when it does (Task 2).
- Original video missing or unreadable: stored photo stays, no error (Task 2).
- Swapping in the sharp image must not reset zoom (Task 3, manual phone check: the image view is aspect-fit to the page, so pixel size does not matter).
- Panning while zoomed must pan, not turn the page (Task 3, manual phone check).

---

### Task 1: Full-resolution frame read

**Files:** Modify `MechView/Media/FrameExtractor.swift`; Test `MechViewTests/MediaTests.swift`

**Interfaces — Produces:**
- `FrameExtractor.longEdgeLimit: CGFloat?` (default `FrameExtractor.maxLongEdge`; `nil` = no limit)
- `static func makeGenerator(asset: AVAsset, longEdgeLimit: CGFloat? = maxLongEdge) -> AVAssetImageGenerator`
- `protocol SharpFrameReading: Sendable { func sharpFrame(original: URL, atSeconds: Double) async throws -> Data }`
- `struct SharpFrameReader: SharpFrameReading` (builds via `FrameExtractorFactory().frames(for:)`, clears the limit)

- [ ] Failing test `aSharpFrameKeepsTheVideosFullSize`: make a 1920x1080 clip with `TestClips`; `SharpFrameReader().sharpFrame(original:atSeconds: 0.5)` decodes to width 1920; `FrameExtractorFactory().frames(for:).jpegFrame(atSeconds: 0.5)` decodes to width 1600.
- [ ] Failing test `aSharpFrameOfAPortraitClipIsUpright`: portrait clip spec → decoded height > width.
- [ ] Run `-only-testing:MechViewTests` for the media suite; expect compile failure.
- [ ] Implement (`maximumSize = .zero` when the limit is `nil`).
- [ ] Run again; expect pass, including the existing generator-settings test.
- [ ] Commit `Frame read at full resolution for the photo viewer`.

### Task 2: Viewer model

**Files:** Create `MechView/Screens/PhotoViewerModel.swift`; Modify `MechView/Screens/RunViewModels.swift` (`ReportCard`); Test create `MechViewTests/PhotoViewerModelTests.swift`

**Interfaces — Consumes:** `SharpFrameReading`, `Annotating`. **Produces:**
- `ReportCard` gains `rawURL: URL?`, `annotatedURL: URL?`, `box: NormalizedBox?`, `timestamp: Double?` (from `box2d` and `usedTimestamp`); `imageURL` and `hasArrow` unchanged.
- `PhotoViewerModel(sections: [ReportSection], startID: String, originalURL: @escaping @Sendable () async -> URL?, frames: any SharpFrameReading, annotator: any Annotating)`
- `items: [ReportCard]` (only `imageURL != nil`, report order), `selection: String`, `arrowOn: Bool`
- `var counter: String` ("2 of 5"), `func canToggleArrow(_:) -> Bool`, `func storedURL(for:) -> URL?`, `func sharpData(for id: String) -> Data?`, `func loadSharp() async` (for `selection`)

- [ ] Failing tests, with a fake reader and fake annotator:
  - `itemsFollowReportOrderAndSkipMissingPhotos`
  - `theArrowStartsOnAndSwapsTheStoredPhoto` (`storedURL` = annotated, then raw)
  - `noToggleWithoutAnArrow`
  - `theSharpFrameGetsTheArrowRedrawn` (annotator called with the sharp bytes, the card's box and severity; `sharpData` differs between arrow on and off, without a second video read)
  - `aFrameThatArrivesAfterSwipingAwayIsDropped`
  - `onlyTheSelectedPageKeepsASharpFrame`
  - `aFailedOrImpossibleReadKeepsTheStoredPhoto` (reader throws; `timestamp == nil`; original `nil`: `sharpData == nil`)
- [ ] Run; expect compile failure.
- [ ] Implement. Cache the raw and annotated sharp bytes for the selection only, so toggling does not re-read.
- [ ] Run; expect pass.
- [ ] Commit `Photo viewer model`.

### Task 3: Viewer screen

**Files:** Create `MechView/Screens/PhotoViewer.swift`, `MechView/Screens/ZoomableImage.swift`; Modify `ReportView.swift`, `RootView.swift`, `App/AppEnvironment.swift`; Test `MechViewUITests/UITests.swift`; Docs `docs/ROADMAP.md`, `docs/VALIDATION.md`

**Interfaces — Consumes:** Task 2. **Produces:**
- `ZoomableImage(image: UIImage)` — UIScrollView, zoom 1...6, double-tap toggles 1 and 3, image aspect-fit to bounds, zoom kept when only the image changes.
- `AppEnvironment.makePhotoViewerModel(runID:sections:startID:) -> PhotoViewerModel`
- Identifiers: `report.photo` (photo button), `viewer.close`, `viewer.counter`, `viewer.component`, `viewer.arrow`

- [ ] Failing UI test `testAReportPhotoOpensTogglesTheArrowAndSwipes` on fixture `report-mixed`: tap first `report.photo`; `viewer.counter` label starts "1 of "; `viewer.arrow` value "On", tap, value "Off"; swipe left; counter starts "2 of "; tap `viewer.close`; `report.header` exists.
- [ ] Run it; expect failure.
- [ ] Implement: card photo becomes a plain-style button (label "Open photo of <component>"); `fullScreenCover`; paged `TabView` bound to `selection`; `.task(id: selection) { await model.loadSharp() }`; images decoded off the main actor.
- [ ] Run it and `-only-testing:MechViewUITests`; expect pass.
- [ ] Tick the ROADMAP line; add phone checks to VALIDATION.md (zoom, pan without paging, sharpness swap keeps zoom, arrow toggle, portrait clip).
- [ ] Commit `Report photo viewer`.
