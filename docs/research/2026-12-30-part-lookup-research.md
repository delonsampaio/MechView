# Research: part numbers by VIN

Backlog item, not approved for building. Source: Gemini (VS Code) research run 2026-12-30, prompt in `docs/GEMINI_PROMPTS.md`. Vendor facts, prices and licences are unverified.

## Answer in short
- No free or open-source source gives authoritative US part numbers by VIN. NHTSA gives vehicle data only.
- Real fitment is paid or through shop accounts: PartsTech, WHI Nexpart, OEC RepairLink (partner-only APIs); MOTOR, TecDoc, SEMA Data/OptiCat (contracts); Partslink24 (browser only, about $35/month, no API).
- eBay APIs are free and carry seller-listed part numbers by year/make/model/engine: not reliable enough for ordering.
- A VIN alone is often not enough: front/rear, left/right, trim options, engine variants, build date, or what is already on the car.

## Recommended first step
No parts integration. Hand parts a block to paste into PartsTech or RepairLink: VIN, decoded vehicle, part name and position, spoken measurement, photo. The shop PDF already carries the VIN, vehicle, technician's words and photo, so what is left is a confirmed part name with position, and a copy button.

## Later
Catalog APIs behind a server with shop logins (M3); shop-system punchout (M4). Needs: owner OK to send the VIN beyond NHTSA, privacy policy and labels, user permission before sharing.

## Rule
Part names come from what the technician says or types, never from a photo alone; part numbers only from a catalog; a person confirms before ordering.

## Free data usable for vehicle details only
NHTSA vPIC (public domain), FuelEconomy.gov, cardog-ai/corgi (offline vPIC decoder), OBDex (CC0 trouble codes). GitHub "part number" datasets are samples or have licences that forbid commercial use.
