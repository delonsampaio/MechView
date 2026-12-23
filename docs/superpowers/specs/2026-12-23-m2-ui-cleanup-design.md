# Report and edit screen cleanup (owner-approved 2026-12-23)

Why: the owner found both screens unintuitive. Sources: screenshots in `docs/ui-review/`, Gemini UX review.

## Report
- No vehicle yet: the card is just "Add vehicle (VIN)" (plus the video-search line). With a vehicle it is unchanged.
- Non-zero count tiles jump to their severity section; each section has a header ("Urgent (1)").
- Edit sits in the card's colour band, next to the part name.
- Photos are capped at 35% of the screen height and carry an expand badge.
- The no-arrow note has no magnifying glass. Cards are solid on a grouped background.

## Edit sheet
- Top: thumbnail and the mechanic's words. Then Part, Measured value, Severity, Summary.
- Severity is three large buttons in the severity colours.
- "Save changes" is pinned at the bottom; Cancel with unsaved changes asks first; a keyboard Done button.

## Left out
Customer view (design with PDF/share), confirmation on Remove (Restore already exists).
