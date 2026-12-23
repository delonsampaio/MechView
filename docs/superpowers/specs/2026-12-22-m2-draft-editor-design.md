# M2 Technician Draft Editor: design

Status: draft, awaiting the owner's approval. Reviewed by Gemini (Carbon). Date: 2026-12-22.

## Intent
The mechanic is the expert. Before a customer reads the report, the mechanic must be able to correct what the AI wrote and what it showed: wrong words, wrong colour, a finding that should not be there, a square in the wrong place, or a poorly chosen frame.

## Goals
- Edit a finding's part name, customer summary, measured value (or clear it) and Red/Yellow/Green colour.
- Remove a wrong finding, and restore it.
- Move and resize the square, add one where there is none, or remove it.
- Choose a clearer still from within 5 seconds of the current one (talk often lags pointing).
- Reset any finding to the AI's original.

## Not now (and why)
- Adding new findings or extra callouts: a separate feature with its own data shape.
- Muting or trimming the video: the report shows stills, so nothing uses it yet.
- Dragging the arrow: it keeps following the square automatically.
- Editing the spoken transcript: it is a record of what was said. It and the removed list stay off any future customer export.

## Anti-goals
- Never overwrite the AI's answer (`pass1.json`, `report.json`, `frames/`, `annotated/`).
- No Gemini call and no network use while editing.

## Approaches considered
1. Text only first: smallest, but leaves bad pictures unfixable.
2. Pictures only first: more work, leaves wrong words in front of customers.
3. Both in one design, built in two stages (chosen by the owner): stage 1 text, colour and remove; stage 2 square and frame. Each stage is installed on the phone and tested before the next.

## What the mechanic sees
- Each report card gets an **Edit** button. It opens a sheet: part name, colour, summary, measured value, the picture, **Remove finding**, **Reset to original**, Cancel and Save. Swiping the sheet away is blocked while there are unsaved changes, and Reset asks first. The Playground warns before a rerun of an edited report.
- Saving updates the report at once: the card moves to its new colour group, the counts change. An edited card shows a small "Edited" mark (on the mechanic's screen only; a future customer export leaves it out).
- Removed findings collapse into "Removed (n)" at the bottom, each with Restore.
- **Picture, stage 2:** tapping it opens a full-screen adjuster. Drag the square to move it, drag a corner to resize, **Remove square** / **Add square**. A frame strip steps through stills about a quarter second apart, up to 5 seconds either side. Changing the frame keeps the square where it is, for the mechanic to move.
- A square the mechanic sets is drawn exactly as set. The automatic breathing room applies only to the AI's squares, so what you drag is what you get. The adjuster opens showing the square as drawn on the report; if you don't touch it, nothing about it changes.

## Data
- `r<N>/edits.json`: `{schemaVersion, updatedAt, overrides}`, one override per edited finding (`FindingOverride`, extended with optional `removed`, `measuredValue`, `frameTimestamp`, and a square edit: `unchanged`, `removed` or `set(box)`).
- Saving writes the new images first, under a fresh name each time (`r<N>/edits/...`), and `edits.json` last, atomically. A failure part way leaves the previous version intact and no stale cached image.
- The marked image is redrawn whenever the colour, square or frame changes. A removed square shows the plain frame. A set square is flagged so no padding is added, including in the full-size redraw of the photo viewer.
- A pure function in `MechViewKit` merges report + edits into what is shown (order, counts, removed list). The report screen, photo viewer and Home summary all use it, including after a retry of a partly failed run.
- The report and its revision number are loaded together, so edits can't be skipped by accident.
- Edits belong to one revision. A Playground rerun starts clean; the old revision keeps its edits.

## Editing gestures (stage 2)
- One drag gesture in a named coordinate space on the fitted photo, with hit-testing (move or corner) as pure code in `MechViewKit`. Small squares keep usable corner targets.
- Positions are stored as 0...1000 of the photo, so rotation changes nothing. The photo is inset from the screen edges.
- Frame strip: exact-time extraction with small thumbnails, never 4K images in the strip.
- This needs a narrow exception to the `CLAUDE.md` rule "never map onto a `GeometryReader` frame": allowed for reading touches in the editor only. Baked images are still drawn in photo pixels.

## Errors
- A failed save keeps the sheet open with a plain message; nothing is half-applied.
- If `edits.json` or the run state can't be read, the report does **not** fall back to the AI's text. It shows an error, and nothing is overwritten.
- If the original video is missing, the frame strip is hidden; the square can still be moved.

## Testing
TDD for the merge function, the edits file and the square geometry (screen point to 0...1000 and back, minimum size, staying inside the photo). View model tests for save, cancel, remove, restore and reset. One UI test per stage. Dragging feel is checked on the phone.

## Left to the builder
Sheet layout details, icons, copy, frame strip styling.
