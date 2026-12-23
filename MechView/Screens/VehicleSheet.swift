import MechViewKit
import SwiftUI

// MARK: - Report card

/// The vehicle card at the top of a report: what is on file for the run, and the way into the sheet.
/// Shown on every loaded report, including one with no findings.
struct VehicleReportCard: View {
    let vehicle: VehicleViewModel
    /// The VIN scan, for the line about the automatic video search. `nil` until the run's video is known.
    var scan: VINScanViewModel?
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // With no vehicle yet the card is just the button, so the findings start higher up.
            if hasVehicle {
                Label("Vehicle", systemImage: "car.fill")
                    .font(.headline)
                summary
            }
            searchLine
                .onChange(of: scan?.cardLine) { _, line in
                    // VoiceOver hears the result without having to find the line.
                    let spoken: String? = switch line {
                    case .found: VINScanViewModel.foundLineText
                    case .needsChecking: VINScanViewModel.needsCheckingLineText
                    case .loadedFromVideo: VINScanViewModel.loadedLineText
                    case .searching, nil: nil
                    }
                    if let spoken { AccessibilityNotification.Announcement(spoken).post() }
                }
            if vehicle.phase == .checking {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Checking\u{2026}").font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(action: onOpen) {
                Label(buttonTitle, systemImage: hasVehicle ? "pencil" : "plus.circle.fill")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("report.addVehicle")
        }
        .padding(hasVehicle ? 14 : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("report.vehicleCard")
    }

    /// What the automatic video search is doing or found. Searching, found and needs-checking only while no VIN
    /// is saved; the "read from the video" note only while the saved VIN is the one it loaded.
    @ViewBuilder
    private var searchLine: some View {
        if let line = scan?.cardLine {
            switch line {
            case .searching where vehicle.savedVIN == nil:
                HStack(spacing: 8) {
                    ProgressView().accessibilityHidden(true)
                    Text(VINScanViewModel.searchingLineText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("report.vinSearchStatus")
            case .found where vehicle.savedVIN == nil:
                reviewButton(VINScanViewModel.foundLineText)
            case .needsChecking where vehicle.savedVIN == nil:
                reviewButton(VINScanViewModel.needsCheckingLineText)
            case .loadedFromVideo where vehicle.savedVIN != nil && vehicle.savedVIN == scan?.autoLoadedVIN:
                Label(VINScanViewModel.loadedLineText, systemImage: "barcode.viewfinder")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("report.vinSearchStatus")
            default:
                EmptyView()
            }
        }
    }

    private func reviewButton(_ text: String) -> some View {
        Button(action: onOpen) {
            Label(text, systemImage: "barcode.viewfinder")
                .font(.footnote.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .accessibilityIdentifier("report.vinSearchStatus")
    }

    private var hasVehicle: Bool { vehicle.savedVIN != nil || vehicle.record?.vehicle != nil }

    private var buttonTitle: String { hasVehicle ? "View or edit vehicle" : "Add vehicle (VIN)" }

    @ViewBuilder
    private var summary: some View {
        if let info = vehicle.record?.vehicle {
            if info.trusted {
                Text(Self.title(for: info))
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label("Unconfirmed vehicle", systemImage: "exclamationmark.triangle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(VehicleStyle.warningText)
            }
            Text("VIN \(info.vin)")
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.secondary)
                .accessibilityLabel("VIN \(VehicleStyle.spelled(info.vin))")
            if let line = vehicle.recallsCardLine {
                Text(line).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("report.vehicleRecallLine")
            }
        } else if let vin = vehicle.savedVIN {
            Text("VIN \(vin)")
                .font(.system(.body, design: .monospaced))
                .accessibilityLabel("VIN \(VehicleStyle.spelled(vin))")
            Text("VIN saved. Open the vehicle to look it up.").font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func title(for info: VehicleInfo) -> String {
        VehicleStyle.title(for: info) ?? "Vehicle details"
    }
}

// MARK: - Sheet

/// Enter a VIN, see the vehicle details NHTSA has for it and the recalls it lists for the model. Closing the sheet does not stop a
/// look-up in flight (the view model owns it); only Cancel does.
struct VehicleSheet: View {
    @Bindable var vehicle: VehicleViewModel
    /// The VIN scan (photo, camera, video). `nil` until the report has found the run's original video.
    let scan: VINScanViewModel?
    /// Puts a picked VIN in the field (the sheet's caller sets `VehicleViewModel.vinText`).
    let onPick: (String) -> Void
    let onDone: () -> Void
    /// The VIN last picked from the scan, so setting the field to it does not count as an edit.
    @State private var pickedVIN: String?
    @FocusState private var vinFocused: Bool
    /// Half height while there is only a VIN to enter, so the controls sit within thumb reach.
    @State private var detent = PresentationDetent.medium
    @State private var position = ScrollPosition(edge: .top)
    /// The entry controls are open under the car on the report. With no car they are always open.
    @State private var changing = false
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Starts a vehicle action and puts the keyboard away so the results are not covered.
    private func start(_ action: @escaping @MainActor () async -> Void) {
        vinFocused = false
        Task { await action() }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // A car on the report shows with its recalls; Change opens the entry controls between them.
                    if hasCar {
                        if vehicle.phase == .checking { checkingRow } else { retryControl }
                        failureMessage
                        if !changing { warningBanner }
                        decodedCard
                        if changing {
                            changeHeader
                            entryControls
                            Divider()
                        }
                        recallsSection
                    } else {
                        entryControls
                    }
                    Text("Vehicle details and recalls from NHTSA (nhtsa.gov).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
            .scrollPosition($position)
            .scrollDismissesKeyboard(.interactively)
            // A newly looked-up car shows from the top, with the entry controls put away.
            .onChange(of: vehicle.record?.vehicle?.vin) { _, vin in
                guard vin != nil else { return }
                changing = false
                position.scrollTo(edge: .top)
            }
            // A change typed and abandoned earlier is not left behind the closed controls.
            .onAppear { vehicle.discardVINEdit() }
            // The check-the-characters note lasts until the field is edited or a look-up starts.
            .onChange(of: vehicle.vinText) { _, text in
                if text != pickedVIN { scan?.verifyNote = nil }
            }
            .onChange(of: vehicle.phase) { _, phase in
                if phase == .checking { scan?.verifyNote = nil }
            }
            .navigationTitle("Vehicle")
            .navigationBarTitleDisplayMode(.inline)
            // A solid bar: the bright Look up button scrolls under it otherwise and bleeds through the blur.
            .toolbarBackground(.background, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            .onChange(of: wantsRoom, initial: true) { _, wants in
                if wants { detent = .large }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                        .accessibilityIdentifier("vehicle.done")
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        // Solid at half height too, so the report doesn't show through the fields.
        .presentationBackground(Color(.systemBackground))
    }

    /// Vehicle details or VINs to choose from don't fit in half a screen, nor does very large text.
    private var wantsRoom: Bool {
        hasCar || vinFocused || scan?.candidates.isEmpty == false || typeSize.isAccessibilitySize
    }

    private var hasCar: Bool { vehicle.record?.vehicle != nil }

    // MARK: VIN entry

    private var changeHeader: some View {
        HStack {
            Text("Change vehicle").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
                vinFocused = false
                changing = false
                vehicle.discardVINEdit()
            } label: {
                Text("Cancel").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("vehicle.changeCancel")
        }
    }

    /// The scan, the VIN field and the look-up buttons.
    @ViewBuilder
    private var entryControls: some View {
        scanSection
        vinSection
        warningForEntry
        suggestedVINButton
        if vehicle.phase != .checking {
            lookUpButtons
            if !hasCar {
                retryControl
                failureMessage
            }
        } else if !hasCar {
            checkingRow
        }
    }

    /// The warning sits by the field; with a closed car it sits above the card instead.
    @ViewBuilder
    private var warningForEntry: some View {
        if !hasCar || changing { warningBanner }
    }

    @ViewBuilder
    private var scanSection: some View {
        if let scan {
            VINScanSection(
                scan: scan,
                onPick: fill,
                onFix: { vin in
                    fill(vin)
                    vinFocused = true
                },
                onPhotoRead: {
                    // Only onto a report with no car: a saved one is never replaced without a tap.
                    guard vehicle.savedVIN == nil, vehicle.vinText.isEmpty, vehicle.phase != .checking,
                          let vin = scan.takePhotoVINToLoad() else { return }
                    scan.reset()
                    lookUp(vin)
                },
                onConfirm: lookUp,
                lookedUpVIN: vehicle.record?.vehicle == nil ? nil : vehicle.savedVIN)
        }
    }

    private func fill(_ vin: String) {
        pickedVIN = vin
        onPick(vin)
    }

    private func lookUp(_ vin: String) {
        fill(vin)
        start { await vehicle.lookUp() }
    }

    private var vinSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("VIN").font(.subheadline.weight(.semibold))
            TextField("17-character VIN", text: $vehicle.vinText)
                .font(.system(.body, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.go)
                .focused($vinFocused)
                .onSubmit {
                    if vehicle.canLookUp, vehicle.vinCheck == .valid { start { await vehicle.lookUp() } }
                }
                .accessibilityLabel("VIN")
                .accessibilityValue(VehicleStyle.spelled(vehicle.vinText))
                .accessibilityIdentifier("vehicle.vinField")
            Text("\(vehicle.vinText.count) of 17 characters")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let note = scan?.verifyNote {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(VehicleStyle.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("vehicle.scanVerifyNote")
            }
        }
    }

    @ViewBuilder
    private var warningBanner: some View {
        if let text = vehicle.warning {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(VehicleStyle.warningText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    Severity.yellow.color.opacity(RunRowStatus.chipTintOpacity),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityIdentifier("vehicle.warning")
        }
    }

    @ViewBuilder
    private var suggestedVINButton: some View {
        if let suggested = vehicle.suggestedVIN {
            Button {
                vehicle.useSuggestedVIN()
            } label: {
                Label("Use suggested VIN \(suggested)", systemImage: "arrow.triangle.2.circlepath")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Use suggested VIN \(VehicleStyle.spelled(suggested))")
            .accessibilityIdentifier("vehicle.suggestedVIN")
        }
    }

    // MARK: Actions

    /// Hidden while the field holds the VIN of the car already shown: there is nothing to look up.
    @ViewBuilder
    private var lookUpButtons: some View {
        if vehicle.record?.vehicle?.vin != vehicle.vinText {
            Button {
                start { await vehicle.lookUp() }
            } label: {
                // "Save VIN only" just for something typed that can't be looked up as it stands.
                Text(vehicle.vinText.isEmpty || vehicle.vinCheck == .valid ? "Look up vehicle" : "Save VIN only")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!vehicle.canLookUp)
            .accessibilityIdentifier("vehicle.lookUp")

            if vehicle.showsOverride {
                Button {
                    start { await vehicle.lookUp(overrideCheck: true) }
                } label: {
                    Text("Look up anyway").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("vehicle.override")
            }
        }
    }

    /// Side by side normally; stacked at accessibility sizes so nothing truncates.
    private var checkingRow: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            ProgressView()
            Text("Checking with NHTSA\u{2026}")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button {
                vehicle.cancel()
            } label: {
                // Inside the label, so the whole 44 pt is the tap target.
                Text("Cancel").frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("vehicle.cancel")
        }
    }

    /// Retry works on the VIN last tried. When the field was edited since, it is hidden (it would retry
    /// the earlier VIN) and a note says what to do instead.
    @ViewBuilder
    private var retryControl: some View {
        if vehicle.canRetry {
            if vehicle.retryTargetsTypedVIN {
                Button {
                    start { await vehicle.retry() }
                } label: {
                    Label("Try again", systemImage: "arrow.clockwise").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("vehicle.retry")
            } else {
                Text("The VIN was changed. Look up the new VIN, or put the earlier one back to try again.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var failureMessage: some View {
        if case .failed(let message) = vehicle.phase {
            Label(message, systemImage: "xmark.octagon.fill")
                .font(.subheadline)
                .foregroundStyle(VehicleStyle.errorText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("vehicle.error")
        }
    }

    // MARK: Decode

    /// "2011 BMW X3" over trim, engine and VIN, with Change.
    @ViewBuilder
    private var decodedCard: some View {
        if let info = vehicle.record?.vehicle {
            VStack(alignment: .leading, spacing: 6) {
                // Side by side normally; stacked at accessibility sizes so neither truncates.
                let header = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(spacing: 8))
                header {
                    Label(
                        info.trusted ? "Vehicle details" : "Unconfirmed vehicle",
                        systemImage: info.trusted ? "checkmark.seal" : "questionmark.diamond"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(info.trusted ? AnyShapeStyle(.secondary) : AnyShapeStyle(VehicleStyle.warningText))
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    if !changing {
                        Button {
                            changing = true
                        } label: {
                            Label("Change", systemImage: "pencil").frame(minHeight: 32)
                        }
                        .buttonStyle(.bordered)
                        .disabled(vehicle.phase == .checking)
                        .accessibilityLabel("Change vehicle")
                        .accessibilityIdentifier("vehicle.change")
                    }
                }
                if !info.trusted {
                    // The warning banner above carries this sentence while the details match the field.
                    if !vehicle.isUnverifiedCurrent {
                        Text(VehicleViewModel.unconfirmedNote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    let nhtsaText = info.errorText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !nhtsaText.isEmpty, !vehicle.isUnverifiedCurrent {
                        Text("NHTSA says: \(nhtsaText)")
                            .font(.footnote)
                            .foregroundStyle(VehicleStyle.warningText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                let title = VehicleStyle.title(for: info)
                if let title {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Vehicle \(title)")
                }
                detailLine("Trim", info.trim)
                detailLine("Engine", info.engine)
                fact("VIN", info.vin, monospaced: true, spoken: VehicleStyle.spelled(info.vin))
                if info.vin != vehicle.vinText {
                    Text("This is the vehicle for the VIN looked up earlier, not the one now in the field.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("vehicle.card")
        }
    }

    /// One compact line (the label is spoken, not shown): trim and engine sit under the title.
    @ViewBuilder
    private func detailLine(_ label: String, _ value: String) -> some View {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            Text(trimmed)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("\(label) \(trimmed)")
        }
    }

    @ViewBuilder
    private func fact(_ label: String, _ value: String, monospaced: Bool = false, spoken: String? = nil) -> some View {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(trimmed)
                    .font(monospaced ? .system(.body, design: .monospaced) : .body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(spoken.map { "\(label) \($0)" } ?? "\(label) \(trimmed)")
        }
    }

    // MARK: Recalls

    /// Shown for every decode: with a lookup, or "Recalls not checked" when none was saved.
    @ViewBuilder
    private var recallsSection: some View {
        if let header = vehicle.recallsHeader, vehicle.record?.recalls != nil || vehicle.recallsNote != nil {
            let status = vehicle.record?.recalls?.status
            VStack(alignment: .leading, spacing: 8) {
                Text(header)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("vehicle.recallsHeader")
                if let note = vehicle.recallsNote {
                    Label(note, systemImage: noteIcon(status))
                        .font(.subheadline)
                        .foregroundStyle(isNotChecked(status) ? AnyShapeStyle(VehicleStyle.warningText) : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("vehicle.recallsNote")
                }
                modelPicker
                ForEach(Array(vehicle.sortedRecalls.enumerated()), id: \.offset) { _, recall in
                    RecallRow(recall: recall)
                }
            }
        }
    }

    /// `nil` (no lookup saved) counts as not checked.
    private func isNotChecked(_ status: RecallLookup.Status?) -> Bool {
        guard let status else { return true }
        if case .notChecked = status { return true }
        return false
    }

    private func noteIcon(_ status: RecallLookup.Status?) -> String {
        switch status {
        case .notChecked?, nil: "wifi.exclamationmark"
        case .needsModelPick?: "list.bullet"
        case .checked?, .noMatch?: "info.circle"
        }
    }

    @ViewBuilder
    private var modelPicker: some View {
        let candidates = vehicle.modelCandidates
        if !candidates.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(candidates, id: \.self) { name in
                    Button {
                        start { await vehicle.pickModel(name) }
                    } label: {
                        Text(name).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vehicle.phase == .checking)
                }
                if let decoded = vehicle.decodedModelName {
                    // Under the decoded name NHTSA finding nothing reads as "no match", never zero recalls.
                    Button {
                        start { await vehicle.useDecodedModelName() }
                    } label: {
                        Text("None of these: it's a \(decoded)")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vehicle.phase == .checking)
                    .accessibilityIdentifier("vehicle.modelPickerNone")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("vehicle.modelPicker")
        }
    }
}

// MARK: - Recall row

/// A pill in a recall row's collapsed header: severity fill with its matching text colour (both themes).
private struct RecallBadge: View {
    let text: String
    let systemImage: String
    let severity: Severity

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.bold))
            .foregroundStyle(severity.onColor)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(severity.color, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct RecallRow: View {
    let recall: Recall
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                detail("Summary", recall.summary)
                detail("Consequence", recall.consequence)
                detail("Remedy", recall.remedy)
                if recall.parkOutSide {
                    Label("NHTSA advises parking outside", systemImage: "house.slash")
                        .font(.footnote.weight(.semibold))
                }
            }
            .padding(.top, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                if recall.parkIt || recall.parkOutSide {
                    // Side by side normally; stacked at accessibility sizes so neither truncates.
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                        : AnyLayout(HStackLayout(spacing: 6))
                    layout {
                        if recall.parkIt {
                            RecallBadge(text: "Do Not Drive", systemImage: Severity.red.systemImage, severity: .red)
                        }
                        if recall.parkOutSide {
                            RecallBadge(text: "Park outside", systemImage: "house.slash", severity: .yellow)
                                .accessibilityIdentifier("vehicle.parkOutsideBadge")
                        }
                    }
                }
                Text(recall.component.isEmpty ? "Recall" : recall.component)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(captionText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // One VoiceOver label for the row title: Do Not Drive, component, report date and campaign.
            .accessibilityElement(children: .combine)
        }
        // The disclosure tints its label with the accent colour; recall text stays neutral.
        .tint(.primary)
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("vehicle.recallRow")
    }

    /// "Reported 1 Mar 2020 · Campaign X"; just "Campaign X" when the report date is unknown.
    private var reportedText: String? {
        // NHTSA dates are parsed as UTC midnight, so format in UTC or a US device shows the day before.
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(identifier: "UTC")!)
        let text = recall.reportReceivedDate?.formatted(style) ?? recall.reportReceivedDateText
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var captionText: String {
        let campaign = "Campaign \(recall.campaignNumber)"
        guard let reported = reportedText else { return campaign }
        return "Reported \(reported) · \(campaign)"
    }

    @ViewBuilder
    private func detail(_ label: String, _ value: String) -> some View {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(trimmed)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Colours

/// Severity text colours for the vehicle sheet, readable on the sheet surface in light and dark.
enum VehicleStyle {
    /// "2011 BMW X3" (year, make, model); `nil` when NHTSA gave none of them.
    static func title(for info: VehicleInfo) -> String? {
        let parts = [info.modelYear, info.make, info.model]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// "1 H G C M ...": one character at a time, so VoiceOver does not read a VIN as a word.
    static func spelled(_ vin: String) -> String {
        vin.map(String.init).joined(separator: " ")
    }

    static var warningText: Color {
        SRGB.adaptive(light: Severity.yellow.textRGB(dark: false), dark: Severity.yellow.textRGB(dark: true))
    }

    static var errorText: Color {
        SRGB.adaptive(light: Severity.red.textRGB(dark: false), dark: Severity.red.textRGB(dark: true))
    }
}
