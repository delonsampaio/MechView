import MechViewKit
import PhotosUI
import SwiftUI
import UIKit

/// "Scan VIN" in the vehicle sheet: the menu, the camera message, the progress or empty/failure line and the
/// candidate rows. A clean read, or a doubtful one the mechanic confirms, is looked up in one tap (`onConfirm`).
/// A read with a wrong check digit only fills the field (`onPick`), and so does "Fix it" (`onFix`).
struct VINScanSection: View {
    let scan: VINScanViewModel
    /// Receives the picked VIN (the sheet puts it in the field).
    let onPick: (String) -> Void
    /// Fill the field with a doubtful VIN and start typing.
    let onFix: (String) -> Void
    /// A photo finished reading: the sheet decides whether its VIN loads by itself.
    let onPhotoRead: () -> Void
    /// A clean VIN, or one the mechanic checked against the car: fill the field and look it up.
    let onConfirm: (String) -> Void
    /// The VIN already looked up for this report: reading it again leaves nothing to check.
    var lookedUpVIN: String?

    @State private var showsCamera = false
    @State private var showsPhotoPicker = false
    @State private var pickerItem: PhotosPickerItem?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    static let cameraDeniedText = "Camera access is off for MechView. Turn it on in Settings to take a photo of the VIN."
    static let cameraRestrictedText = "The camera is restricted on this device. You can still choose a photo, or type the VIN."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            scanButtons
            cameraMessage
            status
            candidatesList
        }
        .fullScreenCover(isPresented: $showsCamera) {
            CameraPicker(
                onCapture: { image in
                    showsCamera = false
                    Task {
                        await scan.scan(camera: image)
                        onPhotoRead()
                    }
                },
                onCancel: { showsCamera = false }
            )
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $showsPhotoPicker, selection: $pickerItem, matching: .images)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            pickerItem = nil
            Task {
                await scan.scan(pickerItem: item)
                onPhotoRead()
            }
        }
        // Back from the Settings app: the permission may have changed.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { scan.refreshCameraAccess() }
        }
    }

    // MARK: Buttons

    /// One tap each, no menu to open first.
    private var scanButtons: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        return VStack(spacing: 10) {
            if scan.cameraAccess == .available || scan.cameraAccess == .notDetermined {
                scanButton("Take photo", "camera", id: "vehicle.scanTakePhoto") { takePhoto() }
            }
            layout {
                scanButton("Choose photo", "photo.on.rectangle", id: "vehicle.scanChoosePhoto") {
                    showsPhotoPicker = true
                }
                if scan.canFindInVideo {
                    scanButton("Find in video", "film", id: "vehicle.scanFindInVideo") {
                        Task { await scan.findInVideo() }
                    }
                }
            }
        }
        .disabled(scan.isBusy)
    }

    private func scanButton(
        _ title: String, _ image: String, id: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: image).frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier(id)
    }

    /// Asks for the permission when needed, and presents the camera only when it exists and was allowed.
    private func takePhoto() {
        Task {
            if await scan.requestCameraIfNeeded(), UIImagePickerController.isSourceTypeAvailable(.camera) {
                showsCamera = true
            }
        }
    }

    /// A refused camera is explained in a row under the buttons.
    @ViewBuilder
    private var cameraMessage: some View {
        if scan.cameraAccess == .denied || scan.cameraAccess == .restricted {
            VStack(alignment: .leading, spacing: 4) {
                Text(scan.cameraAccess == .denied ? Self.cameraDeniedText : Self.cameraRestrictedText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open Settings", destination: url)
                        .font(.footnote.weight(.semibold))
                        .frame(minHeight: 44, alignment: .leading)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("vehicle.scanCameraDenied")
        }
    }

    // MARK: Status

    @ViewBuilder
    private var status: some View {
        switch scan.phase {
        case .reading:
            progressRow("Reading photo\u{2026}")
        case .searchingVideo(let done, let total):
            progressRow(total > 0 ? "Searching video\u{2026} \(done) of \(total)" : "Searching video\u{2026}")
        case .noResult:
            Label(VINScanViewModel.noResultText, systemImage: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("vehicle.scanEmpty")
        case .failed(let text):
            Label(text, systemImage: "xmark.octagon.fill")
                .font(.subheadline)
                .foregroundStyle(VehicleStyle.errorText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("vehicle.scanError")
        case .idle, .results:
            EmptyView()
        }
    }

    /// Side by side normally; stacked at accessibility sizes so nothing truncates.
    private func progressRow(_ text: String) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 12) {
                ProgressView()
                Text(text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("vehicle.scanProgress")
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button {
                scan.cancel()
            } label: {
                // Inside the label, so the whole 44 pt is the tap target.
                Text("Cancel").frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("vehicle.scanCancel")
        }
    }

    // MARK: Candidates

    @ViewBuilder
    private var candidatesList: some View {
        if !scan.candidates.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Possible VINs. Or type it below.")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                ForEach(scan.candidates) { candidate in
                    VINCandidateRow(
                        candidate: candidate, isOnReport: candidate.vin == lookedUpVIN,
                        onUse: { use(candidate) }, onFix: { fix(candidate) })
                }
            }
        }
    }

    /// Looks the VIN up. A failed check digit is never looked up from here: it only fills the field.
    private func use(_ candidate: VINCandidate) {
        let vin = scan.pick(candidate)
        let note = scan.verifyNote
        scan.reset()
        if candidate.checksumMismatch {
            scan.verifyNote = note
            onPick(vin)
        } else {
            onConfirm(vin)
        }
    }

    private func fix(_ candidate: VINCandidate) {
        let vin = scan.pick(candidate)
        let note = scan.verifyNote
        scan.reset()
        scan.verifyNote = note
        onFix(vin)
    }
}

// MARK: - Candidate row

/// One candidate: the VIN, where it was seen, and what the mechanic must check. A clean read is picked by the
/// whole card or its Use button; a doubtful one only by its buttons; one already on the report not at all.
struct VINCandidateRow: View {
    let candidate: VINCandidate
    var isOnReport = false
    let onUse: () -> Void
    let onFix: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    static let verifyBadgeText = "Check against the car"
    static let confirmText = "Yes, it\u{2019}s correct"
    static let fixText = "Fix it"
    static let onReportText = "Already on this report"
    static let mismatchBadgeText = "VIN looks mistyped \u{2014} check against the car"

    private var picksOnTap: Bool { !isOnReport && !candidate.needsVerification }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if isOnReport {
                Label(Self.onReportText, systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("vehicle.scanSaved")
            } else {
                if candidate.needsVerification { badge(Self.verifyBadgeText) }
                if candidate.checksumMismatch { badge(Self.mismatchBadgeText) }
                // Clear of the warning: iOS counts a tap just above a button as a tap on it.
                if candidate.needsVerification { doubtfulButtons.padding(.top, 10) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        // Only a read that needs no check is picked by a tap anywhere on its card.
        .onTapGesture { if picksOnTap { onUse() } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("vehicle.scanCandidate")
    }

    private var header: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            // A mistyped-looking read has no button: VoiceOver picks it from the VIN itself.
            if candidate.checksumMismatch, picksOnTap {
                reading
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Puts this VIN in the field")
                    .accessibilityAction { onUse() }
            } else {
                reading
            }
            if picksOnTap, !candidate.checksumMismatch {
                Button(action: onUse) {
                    Text("Use").font(.headline).frame(minWidth: 44, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .accessibilityHint("Looks this VIN up")
                .accessibilityIdentifier("vehicle.scanUse")
            }
        }
    }

    private var reading: some View {
        VStack(alignment: .leading, spacing: 4) {
            groupedVIN
            Text(Self.sourceText(for: candidate))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("VIN \(Self.spelled(candidate.vin)), \(Self.sourceText(for: candidate))")
    }

    private var doubtfulButtons: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Button(action: onFix) {
                Text(Self.fixText).font(.headline).frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.bordered)
            .accessibilityHint("Puts this VIN in the field to correct it")
            .accessibilityIdentifier("vehicle.scanFix")
            Button(action: onUse) {
                Text(Self.confirmText).font(.headline).frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityHint("Looks this VIN up")
            .accessibilityIdentifier("vehicle.scanConfirm")
        }
    }

    private func badge(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(VehicleStyle.warningText)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("vehicle.scanVerifyBadge")
    }

    /// WMI (3) · VDS (6) · VIS (8). Side by side normally; one per line at accessibility sizes. A string that
    /// is not 17 characters is shown as is.
    @ViewBuilder
    private var groupedVIN: some View {
        let parts = Self.groups(of: candidate.vin)
        if parts.count == 3 {
            let stacked = typeSize.isAccessibilitySize
            let layout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(spacing: 6))
            layout {
                ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                    if index > 0, !stacked { Text("\u{00B7}").foregroundStyle(.secondary) }
                    Text(part)
                }
            }
            .font(.system(.body, design: .monospaced).weight(.semibold))
        } else {
            Text(candidate.vin)
                .font(.system(.body, design: .monospaced).weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Pure helpers

    /// `[WMI, VDS, VIS]` for a 17-character VIN, else `[vin]`.
    static func groups(of vin: String) -> [String] {
        guard vin.count == 17 else { return [vin] }
        let characters = Array(vin)
        return [String(characters[0..<3]), String(characters[3..<9]), String(characters[9..<17])]
    }

    /// "Barcode", "Photo", "Video 0:04" (a barcode read in a video says both).
    static func sourceText(for candidate: VINCandidate) -> String {
        switch candidate.source {
        case .photo:
            return candidate.isBarcode ? "Barcode" : "Photo"
        case .video(let seconds):
            let video = "Video \(clock(seconds))"
            return candidate.isBarcode ? "Barcode \u{00B7} \(video)" : video
        }
    }

    /// m:ss, rounded to the nearest second.
    static func clock(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded()))
        return "\(whole / 60):" + (whole % 60 < 10 ? "0" : "") + "\(whole % 60)"
    }

    /// One character at a time, so VoiceOver does not read a VIN as a word.
    static func spelled(_ vin: String) -> String {
        vin.map(String.init).joined(separator: " ")
    }
}
