# M2: Shop copy PDF (proof of concept)

Status: awaiting owner approval. No app code yet.

## Intent
The mechanic sends a checked report to a coworker (parts, or whoever writes the estimate) as a PDF.
Owner: proof of concept; the shop system that receives it is not known yet.

## Goals
- One **Share PDF** action on a finished report, using the iPhone share sheet.
- Everything needed to order parts and write an estimate, readable without the app.

## Non-goals
Customer copy, logo, phone, prices, labor hours, approvals, links, accounts, integrations, a shop profile
screen, blurring plates.

## Approaches
1. **One shop copy (chosen).** One layout.
2. Shop and customer copies. Two layouts to build and check before the first one is proven.
3. Text list only. Easy to paste, but no photos of the damage.

## Flow
Report screen, **Share PDF** (top right) opens a small sheet: shop name and your name (remembered on this
phone), repair order number (saved with this report), then **Share**. All three may be left empty.

## PDF content, in order
- Header: "Inspection report", RO number, inspection date, shop name, technician name.
- Vehicle, when added: year make model, trim, engine, full VIN. An unconfirmed vehicle says so.
- Findings, Urgent then Monitor then Good, as the app shows them (edits applied, removed ones left out):
  part, measurement, summary, "Technician said" words, and the photo with its arrow or square. Good items
  without a photo are just listed.
- Recalls, when checked: component, campaign number, Do Not Drive and Park outside marks, with "Listed for
  this model year, not confirmed for this vehicle."
- Footer: page numbers.

## Rules
- US Letter, portrait. A finding is not split across pages unless it is taller than a page.
- The VIN leaves the phone only inside a PDF the mechanic chooses to share. It is not in the file name,
  logs or any request. This adds one way out for the VIN beside NHTSA; `CLAUDE.md` is updated to say so.
- The PDF is built on the phone, in a temporary file rebuilt on each share. No network.

## Code shape
A pure builder in `MechViewKit` turns report, vehicle and header fields into ordered blocks of text (tested
with `swift test`). An app renderer draws those blocks and the photos with `UIGraphicsPDFRenderer`. The RO
number uses the existing `scope.repairOrderNumber`.

## Testing
Builder unit tests (order, edits, removed findings, unconfirmed vehicle, empty fields); a renderer test that
opens the PDF and finds the text and page count; one UI test for the button and sheet. Owner checks a shared
PDF on the iPhone.
