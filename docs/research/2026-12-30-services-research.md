# Research: services the technician recommends aloud

Backlog item, not approved for building. Source: Gemini (VS Code) research run 2026-12-30, prompt in `docs/GEMINI_PROMPTS.md`. Vendor facts are unverified unless marked **checked**.

## Proposed first version
- Pass 1 returns a top-level `services` list beside `findings`: client-assigned ID, name, urgency, spoken spec (only if said), technician's words, note.
- No timestamp needed, no frame, no Pass 2, no square.
- Text-only "Recommended Services" section in the report and shop PDF, below Red/Yellow findings, above Good items and recalls; hidden when empty.
- Technician can edit, delete, restore and add services, stored in the edits overlay. Older reports decode with an empty list.
- Later: turn a finding into a service, declined/completed history (M2/M3), customer approval (M3), shop-system jobs (M4).

## Rules for unclear cases
| Spoken | Result |
|---|---|
| "Needs an oil change, cap says 0W-20" | 1 service (due now, 0W-20) |
| "Coolant's old, flush it next visit" | 1 service (due soon) |
| "Rear caliper's leaking, needs a caliper and flush" | 1 red finding, flush noted; no service |
| "Front pads at 2 mil, needs a brake job" | 1 red finding; no service |
| "Oil's clean, oil change is fine" | 1 green finding; no service |
| "Tires even at 7/32, rotate 'em" | 1 green finding + 1 service |
| "At 90k it usually gets plugs, check history" | nothing (no mileage guessing) |
| "maybe a [inaudible] flush" | nothing |

Never filled in by the app: fluid specs, capacities, part numbers, intervals, prices, labor hours.

## To decide at design time (Claude's notes)
- Gemini marks "rotate 'em" as "due soon" although no timing was said. Show plain "Recommended" instead of inventing urgency.
- A flush folded into a leak finding could be missed by estimating. Show it on its own line under that finding ("Also needed: brake fluid flush").

## Data sources
- Own short list of service names in the app: free, no licence risk (recommended for now).
- Free US government (NHTSA vPIC, FuelEconomy.gov): vehicle data only, no capacities, filters or schedules.
- Quick Lube Data (quicklubedata.com), fluids, capacities, filter cross-references, 2000–2027. **Checked 2026-12-30:** $99 / $249 / $599 per month (400 / 1,250 / 4,000 vehicle sessions), from $850 multi-store, 25-session sandbox; results may be stored with a customer's quote or work order; no redistribution or standalone database. Gemini's prices ($79–$349) were wrong.
- Paid, quote only: MOTOR, TecRMI/TecDoc, Autodata, HaynesPro/OATS. Auto Care standards: names and IDs only.
- Vehicle Databases: Gemini says it forbids storing results, which would clash with saved reports. CarMD: credit tiers.
- Open source: no comprehensive, legally clean fluid or schedule dataset found. LubeLogger is github.com/hargata/lubelog (MIT, **checked**; Gemini's link was wrong) and is a tracker app, not a data source.
