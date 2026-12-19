# M2 slice 1 — Vehicle on the report (VIN → NHTSA decode → model-level recalls)

Status: DRAFT for owner approval (2026-12-19). Branch `m2-vehicle`. Nothing is built until this is approved.
Scope: first slice of Milestone 2 (v1.0, `docs/ROADMAP.md`). M1 behaviour and files are untouched; everything here is additive.

## Intent
A mechanic should be able to attach the car's identity to an inspection: type the VIN, see year/make/model/engine, and see NHTSA recalls that exist for that model year, on the same report that carries the video findings. Everything else in M2 (history, PDF, shop profile, editor) needs to know which car an inspection belongs to, so this is the base. The AI stays the scribe: the vehicle data is looked up from NHTSA, never guessed by Gemini.

## Goals
- Enter a VIN on the report screen ("Add vehicle"), validate it locally, decode it with NHTSA vPIC, show a vehicle card.
- Show NHTSA recall campaigns for that year/make/model, clearly labelled as model-level (not proof that a specific car has an open recall).
- Works offline-safe: the VIN is saved at once; lookups can be retried; "not checked" is never shown as "0 recalls".
- Keep the VIN out of every Gemini request (tested).
- Fully testable without the camera (unit tests with real-shaped fixtures, fake provider for view-model tests, one UI fixture).

## Non-goals (this slice)
- Camera/VisionKit scanning (slice 1b, separate branch; the device-only part).
- License-plate lookup (no free source: vPIC takes VINs only; plates stay out, or a free-text note later).
- Vehicle history, declined-work tracking, PDF, shop profile, any Draft Editor work, OBDex.
- Cloud, accounts, anything from M3/M4.

## Anti-goals
- A silent wrong answer: a made-up make/model from a bad VIN, or "0 recalls" when the lookup actually failed or the model name did not match.
- Sending the VIN (or anything) to a service other than NHTSA.

## Verified facts (Gemini research 2026-12-19 + live requests made by Claude the same day)
All checked with real calls unless marked.
- **Decode:** `GET https://vpic.nhtsa.dot.gov/api/vehicles/DecodeVinValues/{VIN}?format=json[&modelyear=YYYY]`, HTTP 200 always (even for garbage). Envelope `{Count, Message, SearchCriteria, Results:[{…}]}`; one flat object with ~154 keys; EVERY value is a string; unknown = `""`. Used keys: `ModelYear, Make, Model, Series, Trim, BodyClass, VehicleType, EngineCylinders, DisplacementL, EngineHP, FuelTypePrimary, DriveType, TransmissionStyle, PlantCountry, ErrorCode, ErrorText, SuggestedVIN, AdditionalErrorText`. The documented partial example (`5UXWX7C5*BA`, modelyear 2011) really returns BMW X3, trim "xDrive35i" (the vPIC docs show it under Series; real data had `Trim`, `Series ""`, so show whichever is non-empty), `ErrorCode "6"`.
- **Trap (found live):** a garbage VIN `12345` returned `Make "SHERMAN + REILLY"` with `ErrorCode "6,8,11"`. So a decode is trusted only when the VIN passes our local check AND ErrorCode is exactly `"0"` (strict: any other code, even an informational one, makes it untrusted) AND year, make and model are non-empty; otherwise it is shown as "unverified" with the NHTSA error text.
- **Recalls:** `GET https://api.nhtsa.gov/recalls/recallsByVehicle?make=&model=&modelYear=` → `{Count, Message, results:[{NHTSACampaignNumber, Component, Summary, Consequence, Remedy, ReportReceivedDate ("DD/MM/YYYY"), Manufacturer, Notes, parkIt(bool), parkOutSide(bool), overTheAirUpdate(bool), Make, Model, ModelYear}]}`. Lowercase `results`; the legacy `Conequence` typo may appear (decode both). **A non-matching model returns HTTP 400 with `{"Count":0,…,"results":[]}`**, so HTTP 400 with an empty results body means "no match", not a network error. There is NO public VIN-level recall API: results are model-level.
- **Model-name bridge:** `GET https://api.nhtsa.gov/products/vehicle/models?modelYear=&make=&issueType=r` → `{count, message, results:[{modelYear, make, model}]}` lists the exact recall-catalog names (seen duplicates, e.g. two "128I", so de-duplicate).
- **Terms/limits:** no key; HTTPS; public-domain US government data usable commercially; vPIC throttles automated bursts (exact numbers undocumented, unverified). We make 2-3 calls per lookup, user-initiated.
- **Checksum (49 CFR 565):** 17 chars, no I/O/Q, weights `[8,7,6,5,4,3,2,10,0,9,8,7,6,5,4,3,2]`, transliteration A-H=1-8, J-N=1-5, P=7, R=9, S-Z=2-9, `sum % 11` (10 → "X") must equal position 9. Sanity-checked: `1HGCM82633A004352` is valid (check digit 3).
- **Unverified / for the slice 1b research:** Code 39 "I"-prefix rule on door-jamb barcodes; App Review's view on VINs in the nutrition label (no privacy manifest entry is needed for ephemeral, unlinked gov lookups in Gemini's reading; verify before store release).

## Live finding from the owner's phone (2026-12-19) that changes the recall flow
The recall-catalog bridge (`products/vehicle/models?...&issueType=r`) is NOT a reliable list of names that `recallsByVehicle` accepts. For a 2023 Tesla Model Y the catalog offered `MODEL Y (ALL VARIANTS) LATER RELEASE`, `MODEL Y (All Variants)`, `MODEL Y RWD EARLY RELEASE` and `MODEL Y RWD LATER RELEASE`, and every one of them returned HTTP 400 with zero recalls, while the plain vPIC name `Model Y` returned 17 recalls (case-insensitive). Also: `recallsByVehicle` returns the same HTTP 400 + empty body both for unrecognised names and for real models that simply have no recalls (e.g. 2026 Honda Accord), so a definitive "0 recalls" can never be derived from it.
New rules (these replace the earlier catalog-first rules where they conflict):
1. **Direct first.** Always call `recallsByVehicle` with the vPIC make/model/year first. Results found => `.checked` (at least one recall).
2. If the direct call is 400/empty, consult the catalog: a name that equals the vPIC name after alphanumeric folding (e.g. `F150` vs `F-150`) is tried automatically; other look-alike names (token-prefix candidates) are each PROBED with `recallsByVehicle` (cap 6 probes, most similar first) and only candidates that actually return recalls are offered in the picker. Picking one yields `.checked` with its recalls. Look-alikes are still never auto-picked.
3. `.checked` therefore always has at least one recall. Zero results is `.noMatch` ("NHTSA lists no recalls under this name. NHTSA returns the same reply for a model with no recalls and for a name it does not recognise; check the VIN at nhtsa.gov/recalls"), never "0 recalls".
4. A user override or the "None of these" action that returns nothing is `.noMatch`, not `.checked` with 0.

## Approaches considered
1. **Typed VIN first, camera scan as slice 1b (recommended).** Everything except scanning is testable on the Mac and simulator, and scanning is a self-contained add-on once the data path is proven. Cost: the scan wow-factor arrives one step later.
2. Scan first. Needs a physical phone for every test round and hides data-path bugs behind camera flakiness.
3. "Vehicle first" flow (enter the car before recording). Changes the M1 capture flow, which just passed validation; revisit with the M2 camera UI.
Decision requested: approach 1.

## Design
**MechViewKit (UIKit-free, Foundation only):**
- `VIN` value type: normalise (trim, uppercase, strip spaces/dashes), `check` → `.valid | .checksumMismatch | .badCharacters | .wrongLength`. Only `.valid` auto-decodes; the others allow lookup behind an "override" tap (older, non-US, or imported cars), and < 17 characters skips auto-decode (manual year/make/model entry is a later slice).
- `VehicleInfo` (Codable, Sendable): vin, modelYear, make, model, trim (series fallback), bodyClass, engine summary (cylinders/displacement/hp/fuel), driveType, plantCountry, `errorCodes: [String]`, `errorText`, `suggestedVIN`, `trusted: Bool`, `source = "NHTSA vPIC"`, `decodedAt`.
- `RecallLookup` (Codable): `status` = `.checked` (at least one recall; superseded wording was "a catalog name, zero or more results", see the live finding above), `.noMatch` (NHTSA returned nothing under every name asked: the vPIC name after the catalog probes all came back empty, a picked name, or "None of these"; can mean none exist or NHTSA does not recognise the name; never shown as 0 recalls; wording per Task 9: "NHTSA lists no recalls for {year make model}. NHTSA gives the same reply for a model with no recalls and for a name it does not recognise, so check the VIN at nhtsa.gov/recalls."), `.notChecked(reason)` (offline/timeout/HTTP error), `.needsModelPick(candidates:[String])`; `queriedMake/Model/Year`; `recalls:[Recall]`; `fetchedAt`. `Recall`: campaignNumber, component, summary, consequence, remedy, reportReceivedDate (parsed `DD/MM/YYYY`, kept as string fallback), manufacturer, notes, parkIt, parkOutSide, overTheAirUpdate.
- `VehicleDataProvider` protocol (the M2 seam named in the roadmap): `decode(_ vin: VIN) async throws -> VehicleInfo` and `recalls(for: VehicleInfo) async -> RecallLookup`. `NHTSAVehicleProvider` implements it on the existing `HTTPTransport` protocol but with its OWN `URLSessionTransport` instance (15 s request timeout; the Gemini transport's 300 s timeouts must not be reused).
- *(Superseded by the live finding above: direct first, catalog names only probed, never a checked zero.)* Model-name matching: fetch recall-catalog models for year+make; exact case-insensitive or alphanumeric-only equality is auto-picked; prefix matches (e.g. Mustang vs Mustang Mach-E, CX-3 vs CX-30) are only ever offered as picker candidates, never auto-picked; no candidates → direct lookup then `.noMatch`. HTTP 400 + empty `results` from recallsByVehicle → `.checked(0)` only if the model came from the catalog match; otherwise `.needsModelPick`.
- `VehicleRecord` (Codable): enteredVIN, `vehicle: VehicleInfo?`, `recalls: RecallLookup?`, `updatedAt`. Stored per inspection as `vehicle.json` in the run folder via a new `RunFile.vehicle` case (additive; not per revision, since the car is the same across Playground reruns). On save, `RunState.scope.vehicleId` = the VIN (the M1 seam).
- The VIN never enters `PromptBuilder`/`GeminiClient` (test: build requests for a run that has a vehicle and assert the VIN string appears nowhere).

**App (`MechView` target):**
- `VehicleViewModel` (`@MainActor @Observable`): `idle → checking → decoded/unverified/failed`; saves the VIN to `vehicle.json` before any network call; Retry re-runs only the missing parts; all provider calls behind `any VehicleDataProvider`.
- `VehicleSheet`: VIN field (monospaced, uppercase, live length and check feedback), "Look up", then result: vehicle card, warning banner for unverified decodes with NHTSA's text and a one-tap "Use suggested VIN" when `SuggestedVIN` is non-empty, recall list (campaign, component, summary expandable, Do-Not-Drive badge for `parkIt`), model picker when needed, and an offline state "Recalls not checked (offline)" with Retry.
- Disclaimer under recalls: "Recalls NHTSA lists for this model year (not confirmed for this specific vehicle). Check the VIN at nhtsa.gov/recalls." Source line: "Vehicle data: NHTSA vPIC. Recalls: NHTSA."
- `ReportView` header gets a Vehicle card (or an "Add vehicle (VIN)" button when none). No change to the video flow, the pipeline or the Home list.

**Tests:** canned JSON fixtures copied from the real responses above (public example VIN only); VIN check table incl. `1HGCM82633A004352`; provider tests (garbage-VIN trap, 400+empty body, `Conequence`, bool/string types, duplicates in the model list, timeouts); view-model tests with a fake provider (offline, retry, suggested VIN, model pick); a report/store round-trip for `vehicle.json` and old runs without it; a UI fixture screenshot test. Live NHTSA test only behind an env flag run by the controller.

## Risks and handling
Recall model mismatch → picker, never "0". Bad/partial VIN with an invented make → untrusted warning. Offline bay → VIN saved, lookups retry later, labelled "not checked". Old or non-17-character VINs → lookup behind an override, no checksum block. NHTSA throttling/outage → friendly retry state, never blocks the report.

## Left to the builder
File/type names inside the package, SwiftUI composition, exact copy, fixture details — within the rules above.

## Open items for the owner
Approve approach 1 and the design. My calls (change any): VIN entry lives on the report screen only; recalls are shown as model-level with the disclaimer; license plates are not looked up.
