# M2 Technician Draft Editor: design

Status: draft, awaiting the owner's approval. Date: 2026-12-22.

## Intent
The mechanic is the expert. Before a customer reads the report, the mechanic must be able to correct what the AI wrote and what it showed: wrong words, wrong colour, a finding that should not be there, a square in the wrong place, or a poorly chosen frame.

## Goals
- Edit a finding's part name, customer summary and Red/Yellow/Green colour.
- Remove a wrong finding, and restore it.
- Move and resize the square, add one where there is none, or remove it.
- Choose a clearer still from within 2 seconds of the current one.
- Reset any finding to the AI's original.

## Not now (and why)
- Adding new findings or extra callouts: a separate feature with its own data shape.
- Muting or trimming the video: the report shows stills, so nothing uses it yet.
- Dragging the arrow: it keeps following the square automatically.
- Editing the measured value or the spoken transcript: the transcript is a record of what was said.

## Anti-goals
- Never overwrite the AI's answer (`pass1.json`, `report.json`, `frames/`, `annotated/`).
- No Gemini call and no network use while editing.

## Approaches considered
1. Text only first: smallest, but leaves bad pictures unfixable.
2. Pictures only first: more work, leaves wrong words in front of customers.
3. Both in one design, built in two stages (chosen by the owner): stage 1 text, colour and remove; stage 2 square and frame. Each stage is installed on the phone and tested before the next.

## What the mechanic sees
- Each report card gets an **Edit** button. It opens a sheet: part name, colour, summary, the picture, **Remove finding**, **Reset to original**, Cancel and Save.
- Saving updates the report at once: the card moves to its new colour group, the counts change. An edited card shows a small "Edited" mark (on the mechanic's screen only; a future customer export leaves it out).
- Removed findings collapse into "Removed (n)" at the bottom, each with Restore.
- **Picture, stage 2:** tapping it opens a full-screen adjuster. Drag the square to move it, drag a corner to resize, **Remove square** / **Add square**. A frame strip steps through stills about a quarter second apart, up to 2 seconds either side. Changing the frame keeps the square where it is, for the mechanic to move.
- A square the mechanic sets is drawn exactly as set. The automatic breathing room applies only to the AI's squares, so what you drag is what you get.

## Data
- `r<N>/edits.json`: one entry per edited finding (`FindingOverride`, extended with optional `removed`, `frameTimestamp`, and the square: unchanged, removed, or a `box_2d`). Written atomically through `InspectionStore`.
- A chosen frame and its marked copy go to `r<N>/edits/frames/<id>.jpg` and `r<N>/edits/annotated/<id>.jpg`.
- A pure function in `MechViewKit` merges report + edits into what is shown (order, counts, removed list). The report screen, photo viewer and Home summary all use it.
- Edits belong to one revision. A Playground rerun starts clean; the old revision keeps its edits.

## Errors
- A failed save keeps the sheet open with a plain message; nothing is half-applied.
- An unreadable `edits.json` shows the AI's report with a notice that the edits could not be loaded, and does not overwrite the file.
- If the original video is missing, the frame strip is hidden; the square can still be moved.

## Testing
TDD for the merge function, the edits file and the square geometry (screen point to 0...1000 and back, minimum size, staying inside the photo). View model tests for save, cancel, remove, restore and reset. One UI test per stage. Dragging feel is checked on the phone.

## Left to the builder
Sheet layout details, icons, copy, frame strip styling.
