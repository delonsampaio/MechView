import MechViewKit
import SwiftUI
import UIKit

/// The few things a coworker needs that the video doesn't say, then the system share sheet.
@MainActor @Observable
final class SharePDFViewModel: Identifiable {
    private static let shopKey = "share.shopName"
    private static let technicianKey = "share.technician"

    var shopName = ""
    var technician = ""
    var repairOrder = ""
    var odometer = ""
    struct Suggestion: Identifiable, Equatable {
        let value: String
        let source: String
        var id: String { source }
        var label: String { "Use \(value), \(source)" }
    }

    private var found: [Suggestion] = []
    /// What the video offers, while the odometer box is empty. Two only when they disagree.
    var suggestions: [Suggestion] { odometer.isEmpty ? found : [] }
    /// The dashboard at the moment the mileage was readable.
    private(set) var odometerPhoto: Data?
    private(set) var isReadingPhoto = false
    var includesOdometerPhoto = true
    /// Both names are already known, so they can show as one line.
    private(set) var namesAreSaved = false
    @ObservationIgnored private var loaded: (shop: String, technician: String)?
    private(set) var errorMessage: String?
    private(set) var isMaking = false

    let runID: UUID
    @ObservationIgnored private let store: any InspectionStore
    @ObservationIgnored private let cards: [ReportCard]
    @ObservationIgnored private let vehicle: VehicleRecord?
    @ObservationIgnored private let date: Date
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let frames: any FrameSourceFactory

    init(
        runID: UUID, store: any InspectionStore, cards: [ReportCard], vehicle: VehicleRecord?, date: Date,
        defaults: UserDefaults = .standard, frames: any FrameSourceFactory = FrameExtractorFactory()
    ) {
        self.runID = runID
        self.store = store
        self.cards = cards
        self.vehicle = vehicle
        self.date = date
        self.defaults = defaults
        self.frames = frames
    }

    func load() async {
        let state = try? await store.state(for: runID)
        shopName = state?.shopName ?? defaults.string(forKey: Self.shopKey) ?? ""
        technician = state?.technician ?? defaults.string(forKey: Self.technicianKey) ?? ""
        repairOrder = state?.scope?.repairOrderNumber ?? ""
        odometer = state?.odometer ?? ""
        found = []
        if let shown = state?.shownOdometer { found.append(Suggestion(value: shown, source: "seen on the dashboard")) }
        if let heard = state?.spokenOdometer, found.first.map({ digits($0.value) != digits(heard) }) ?? true {
            found.append(Suggestion(value: heard, source: "heard in the video"))
        }
        includesOdometerPhoto = state?.omitsOdometerPhoto != true
        namesAreSaved = !shopName.isEmpty && !technician.isEmpty
        loaded = (shopName, technician)

        guard let state, let seconds = state.odometerSeconds else { return }
        isReadingPhoto = true
        defer { isReadingPhoto = false }
        // Without the video there is simply no picture.
        let original = store.url(for: .original(state.originalFileName), run: runID)
        odometerPhoto = try? await frames.frames(for: original).jpegFrame(atSeconds: seconds)
    }

    private func digits(_ text: String) -> String { text.filter(\.isNumber) }

    func use(_ suggestion: Suggestion) { odometer = suggestion.value }

    /// Keeps what was typed, with this report and as the phone's default names. Closing the sheet calls it.
    func save() async { await save(stampingNames: false) }

    private func save(stampingNames: Bool) async {
        // Nothing to keep before the sheet has its values; saving then would erase them.
        guard let loaded else { return }
        let shopChanged = shopName != loaded.shop, technicianChanged = technician != loaded.technician
        // Only a name typed now becomes the default: re-sharing an old report must not.
        if shopChanged { defaults.set(shopName, forKey: Self.shopKey) }
        if technicianChanged { defaults.set(technician, forKey: Self.technicianKey) }
        let ro = trimmed(repairOrder), miles = trimmed(odometer)
        let shop = shopName, tech = technician, omitsPhoto = includesOdometerPhoto ? nil : true as Bool?
        // A failure here only means retyping next time.
        _ = try? await store.update(runID) { state in
            var scope = state.scope ?? InspectionScope()
            scope.repairOrderNumber = ro.isEmpty ? nil : ro
            state.scope = scope
            state.odometer = miles.isEmpty ? nil : miles
            state.omitsOdometerPhoto = omitsPhoto
            if stampingNames || shopChanged { state.shopName = shop }
            if stampingNames || technicianChanged { state.technician = tech }
        }
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Saves what was typed and writes the PDF to a temporary file.
    func makePDF() async -> URL? {
        guard !isMaking else { return nil }
        isMaking = true
        defer { isMaking = false }
        errorMessage = nil
        await save(stampingNames: true)
        let ro = trimmed(repairOrder), miles = trimmed(odometer)

        let document = ShopDocument.make(
            header: ShopHeader(shopName: shopName, technician: technician, repairOrder: ro, odometer: miles),
            dateText: date.formatted(date: .abbreviated, time: .shortened),
            vehicle: vehicle,
            findings: cards.map {
                ShopFinding(
                    id: $0.id, severity: $0.severity, component: $0.component, measurement: $0.measuredValue,
                    summary: $0.customerSummary, transcript: $0.transcript, troubleCodes: $0.troubleCodes)
            })
        var photos = Dictionary(cards.compactMap { card in card.imageURL.map { (card.id, $0) } }) { first, _ in first }
        do {
            let folder = URL.temporaryDirectory.appendingPathComponent("ShopPDF", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if includesOdometerPhoto, let odometerPhoto {
                let url = folder.appendingPathComponent("dashboard.jpg")
                try odometerPhoto.write(to: url, options: .atomic)
                photos[ShopDocument.odometerPhotoID] = url
            }
            let data = ShopPDFRenderer.render(document, photos: photos)
            // The VIN is never part of the name.
            let safe = ro.map { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" ? $0 : "-" }
            let name = safe.isEmpty ? "Inspection" : "Inspection RO \(String(safe.prefix(30)))"
            let url = folder.appendingPathComponent(name).appendingPathExtension("pdf")
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            errorMessage = "The PDF couldn't be saved. Check the free space and try again."
            return nil
        }
    }
}

struct SharePDFSheet: View {
    @Bindable var model: SharePDFViewModel
    let onClose: () -> Void
    @State private var file: SharedFile?
    @State private var editingNames = false
    @FocusState private var repairOrderFocused: Bool

    private struct SharedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("This job") {
                    field("RO number", $model.repairOrder, id: "share.repairOrder", keyboard: .numbersAndPunctuation)
                        .focused($repairOrderFocused)
                    field("Odometer", $model.odometer, id: "share.odometer", keyboard: .numbersAndPunctuation)
                    ForEach(model.suggestions) { suggestion in
                        Button(suggestion.label) { model.use(suggestion) }
                            .accessibilityIdentifier("share.useOdometer")
                    }
                }
                if let data = model.odometerPhoto, let image = UIImage(data: data) {
                    Section("Dashboard from the video") {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 200)
                            .accessibilityLabel("Dashboard from the video")
                        Toggle("Add this photo to the PDF", isOn: $model.includesOdometerPhoto)
                            .accessibilityIdentifier("share.includeOdometerPhoto")
                    }
                }
                Section("Remembered on this phone") {
                    if model.namesAreSaved && !editingNames {
                        HStack {
                            Text("\(model.shopName) \u{00B7} \(model.technician)")
                            Spacer()
                            Button("Edit") { editingNames = true }
                                .accessibilityIdentifier("share.editNames")
                        }
                    } else {
                        field("Shop name", $model.shopName, id: "share.shopName")
                        field("Technician name", $model.technician, id: "share.technician")
                    }
                }
                if let error = model.errorMessage {
                    Text(error).foregroundStyle(.red)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                Button {
                    Task {
                        if let url = await model.makePDF() { file = SharedFile(url: url) }
                    }
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isMaking || model.isReadingPhoto)
                .padding(16)
                .background(.bar)
                .accessibilityIdentifier("share.send")
            }
            .navigationTitle("Share PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onClose)
                }
            }
        }
        .task {
            await model.load()
            if model.repairOrder.isEmpty { repairOrderFocused = true }
        }
        // Done, a swipe down and a finished share all end here.
        .onDisappear { Task { await model.save() } }
        .sheet(item: $file) { shared in
            ActivityView(url: shared.url) {
                file = nil
                onClose()
            }
        }
    }

    private func field(
        _ title: String, _ text: Binding<String>, id: String, keyboard: UIKeyboardType = .default
    ) -> some View {
        LabeledContent(title) {
            TextField("Optional", text: text)
                .keyboardType(keyboard)
                .autocorrectionDisabled()
                .multilineTextAlignment(.trailing)
                .accessibilityIdentifier(id)
        }
    }
}

/// The system share sheet: Messages, Mail, AirDrop, Files.
private struct ActivityView: UIViewControllerRepresentable {
    let url: URL
    /// Called only when something was actually sent or saved, not when the sheet is dismissed.
    let onShared: @MainActor () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            if completed { MainActor.assumeIsolated { onShared() } }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
