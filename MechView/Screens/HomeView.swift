import MechViewKit
import PhotosUI
import SwiftUI

struct HomeView: View {
    @State var model: HomeViewModel
    /// Pushes a screen on the root stack.
    let navigate: (Route) -> Void
    /// Opens the hidden Prompt Playground (long press on the title).
    var onOpenPlayground: () -> Void = {}
    /// Opens the bay camera. `nil` where there is no camera.
    var onRecord: (() -> Void)?
    var hasPendingRecording = false

    @State private var pickerItem: PhotosPickerItem?
    @State private var isLoadingPick = false

    var body: some View {
        List {
            if let problem = model.keyProblem {
                Section { KeyBanner(message: problem) }
            }
            if hasPendingRecording, let onRecord {
                Section {
                    Button(action: onRecord) {
                        Label("Unfinished recording", systemImage: "video.badge.ellipsis")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("home.pendingRecording")
                }
            }
            Section {
                ForEach(model.rows) { row in
                    NavigationLink(value: row.route) {
                        RunRowView(row: row)
                    }
                    .frame(minHeight: 56)
                    .accessibilityIdentifier("home.runRow")
                }
            } footer: {
                Text(BuildInfo.text)
                    .font(.caption2)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("home.buildStamp")
            }
        }
        .overlay {
            if model.rows.isEmpty {
                ContentUnavailableView(
                    "No inspections yet",
                    systemImage: "car.side",
                    description: Text(model.emptyDescription))
                .allowsHitTesting(false)
            }
        }
        .safeAreaInset(edge: .bottom) { startButtons }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("MechView")
                    .font(.headline)
                    .onLongPressGesture(minimumDuration: 1.0) { onOpenPlayground() }
                    .accessibilityIdentifier("home.title")
            }
        }
        .task { await model.observe() }
        .alert(model.errorTitle, isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .confirmationDialog(
            "This video is longer than 3 minutes",
            isPresented: confirmBinding, titleVisibility: .visible
        ) {
            Button("Analyze anyway") {
                // Claim synchronously: the dialog's binding reset (which cancels) runs right after this.
                if let claimed = model.claimPendingImport() {
                    Task { handle(await model.runConfirmedImport(claimed)) }
                }
            }
            Button("Cancel", role: .cancel) { model.cancelPendingImport() }
        } message: {
            Text("Long videos take longer to upload and analyze, and may use more of your daily service limit.")
        }
    }

    // MARK: Pieces

    /// Record is the main way in; picking a video stays available under it.
    private var startButtons: some View {
        VStack(spacing: 8) {
            if let onRecord {
                Button(action: onRecord) {
                    Label("Record inspection", systemImage: "video.fill")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(.white)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .disabled(!model.canImport)
                .opacity(model.canImport ? 1 : 0.4)
                .accessibilityIdentifier("home.record")
            }
            chooseVideoButton
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var chooseVideoButton: some View {
        // The label closure is nonisolated, so read the state here. The long-import flag covers the
        // copy that starts after "Analyze anyway", when the picker's own spinner is already gone.
        let loading = isLoadingPick || model.isImportingConfirmed
        let secondary = onRecord != nil
        return PhotosPicker(selection: $pickerItem, matching: .videos) {
            HStack(spacing: 8) {
                if loading {
                    ProgressView()
                } else {
                    Image(systemName: "video.badge.plus")
                }
                Text(loading ? "Loading video\u{2026}" : "Choose video")
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(secondary ? Color.accentColor : Color.white)
            .background(
                secondary ? Color.accentColor.opacity(0.12) : Color.accentColor,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .disabled(!model.canImport || loading)
        .opacity(model.canImport ? 1 : 0.4)
        .accessibilityIdentifier("home.newInspection")
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            pickerItem = nil
            Task { await handlePicked(item) }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }

    private var confirmBinding: Binding<Bool> {
        Binding(get: { model.pendingLongImport }, set: { if !$0 { model.cancelPendingImport() } })
    }

    // MARK: Import

    private func handlePicked(_ item: PhotosPickerItem) async {
        isLoadingPick = true
        defer { isLoadingPick = false }
        do {
            guard let file = try await item.loadTransferable(type: VideoFile.self) else {
                model.errorMessage = "That video couldn't be loaded. Pick a different one."
                return
            }
            handle(await model.importVideo(file.url))
        } catch {
            model.errorMessage = "That video couldn't be loaded. Pick a different one."
        }
    }

    private func handle(_ outcome: ImportOutcome) {
        if case .started(let id) = outcome { navigate(.processing(id)) }
        // The other outcomes are already shown through `errorMessage` or the confirmation dialog.
    }
}

// MARK: - Rows

private struct KeyBanner: View {
    let message: String

    var body: some View {
        Label {
            Text(message).font(.subheadline)
        } icon: {
            Image(systemName: "key.slash.fill").foregroundStyle(Severity.red.color)
        }
        .padding(.vertical, 6)
        .accessibilityIdentifier("home.keyBanner")
    }
}

private struct RunRowView: View {
    let row: HomeRow
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                // The chip drops under the dot so the date and the details keep the full width.
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        dot
                        StatusChip(status: row.status)
                    }
                    texts
                }
            } else {
                HStack(spacing: 12) {
                    dot
                    texts
                    Spacer(minLength: 8)
                    StatusChip(status: row.status)
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var dot: some View {
        Circle()
            .fill(row.worstSeverity?.color ?? Color.secondary.opacity(0.3))
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 4) {
            let date = row.state.createdAt.formatted(date: .abbreviated, time: .shortened)
            // With a car, its name leads and the date drops under it.
            Text(row.vehicleName ?? date)
                .font(.headline)
            if row.vehicleName != nil {
                Text(date)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var detail: String {
        var parts: [String] = []
        if let seconds = row.state.durationSeconds {
            parts.append(Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond)))
        }
        if row.status == .ready || row.status == .partial, let count = row.findingCount {
            parts.append(count == 1 ? "1 finding" : "\(count) findings")
            if let worst = row.worstSeverity { parts.append(worst.label) }
        }
        return parts.joined(separator: " \u{00B7} ")
    }
}

private struct StatusChip: View {
    let status: RunRowStatus

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(status.tintRGB.color.opacity(RunRowStatus.chipTintOpacity), in: Capsule())
            .foregroundStyle(status.chipText)
    }

    private var title: String {
        switch status {
        case .processing: "In progress"
        case .failed: "Failed"
        case .partial: "Partial"
        case .ready: "Ready"
        }
    }
}
