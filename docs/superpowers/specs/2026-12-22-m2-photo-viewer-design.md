# M2: Report photo viewer (short design)

Status: approved by the owner 2026-12-22, including the sharper frame.

## Intent
The mechanic (or the customer looking over their shoulder) can look closely at the part behind a finding: full screen, zoomed, with the arrow out of the way, and as sharp as the recorded video allows.

## Goals
- Tap a finding photo on the report to open it full screen.
- Pinch and double-tap zoom, pan.
- Arrow on/off.
- Swipe between findings.
- A sharper frame, re-read from the original video at full resolution.

## Non-goals
No editing, saving, sharing or exporting. No picking a different moment in the video (that belongs to the Technician Draft Editor). No Gemini call and no network. No swipe-down-to-dismiss.

## Approaches
1. **UIScrollView inside a paging SwiftUI TabView (chosen).** Zoom, pan and paging cooperate as they do in Photos. Cost: one small UIKit wrapper.
2. Pure SwiftUI magnify and drag gestures. Rejected: they fight with paging and need hand-written limits and momentum.

## Behavior
- Order is report order (Red, Yellow, Green); findings with no photo are skipped. A counter reads "2 of 5".
- Bottom: component name, severity, and the Arrow button. Top: close button.
- Arrow starts on. The button shows only when the finding has an arrow and both the plain and the arrow photo exist.
- **Sharper frame:** the viewer shows the stored photo at once, then re-reads the original video at the same timestamp with no size limit and swaps it in, keeping zoom and position. Stored photos are at most 1600 px on the long side; a 4K clip gives 3840 px. The same timestamp keeps the arrow box correct; the arrow is redrawn on the full-size frame with the same renderer.
- Only the page on screen holds a full-size frame (about 33 MB decoded for 4K).
- Nothing is written to disk.
- If the sharper frame cannot be had (original video missing, older report without a timestamp, read failure), the stored photo stays. No error message.
- VoiceOver: the photo button says "Open photo of <component>"; the viewer's controls are labelled.

## Left to the builder
Zoom limits, double-tap zoom level, visual styling.
