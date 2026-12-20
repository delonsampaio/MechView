# Task 10: recall report date in the collapsed row, recall ordering

Branch m2-ux-polish.

## Changes
- `VehicleViewModel.sortedRecalls`: Do-Not-Drive (`parkIt`) first, then newest `reportReceivedDate` first, nil dates last, ties keep NHTSA order (stable). The sheet iterates it; header and count text unchanged.
- `VehicleSheet.swift` `RecallRow`: caption is now "Reported {abbreviated date} · Campaign X" (date from `reportReceivedDate`, else `reportReceivedDateText`, else just "Campaign X"). Wraps, no fixed widths. The duplicate "Received" row is gone from the expanded details. The date is formatted in UTC because the parser stores UTC midnight (a US device would otherwise show the day before). The row title VStack uses `.accessibilityElement(children: .combine)`, so VoiceOver reads Do Not Drive, component, date and campaign. All identifiers unchanged.
- `UITestFixtures.swift` `ReadyVehicleProvider`: both recalls now carry real, distinct `reportReceivedDate` values (2020-03-01, 2021-06-15), kept alongside the original text.
- `VehicleViewModelTests`: new `sortedRecallsPutDoNotDriveFirstThenNewestWithUndatedLastAndTiesStable` (9 fake recalls: parkIt dated/undated, newest, ties, undated).

## Verification
- MechViewTests (2 workers): 174 passed, 0 failed, including the new test.
- MechViewUITests (1 worker, once): 10 passed, 0 failed. The UI test and the screenshot step needed no change.
- Screenshot: .../scratchpad/m2-screens3/testVehicleSheetLooksUpAndShowsRecalls-vehicle-recalls.png

## Notes
- Earlier unit/UI runs did not recompile the changed sources (an interrupted build left stale state; the new test did not appear in the results). I touched the changed files and rebuilt, and the new test then ran and passed.
- `MechView.xcodeproj/project.pbxproj` was modified before this task and is not committed.
