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
    private(set) var errorMessage: String?
    private(set) var isMaking = false

    let runID: UUID
    @ObservationIgnored private let store: any InspectionStore
    @ObservationIgnored private let cards: [ReportCard]
    @ObservationIgnored private let vehicle: VehicleRecord?
    @ObservationIgnored private let date: Date
    @ObservationIgnored private let defaults: UserDefaults

    init(
        runID: UUID, store: any InspectionStore, cards: [ReportCard], vehicle: VehicleRecord?, date: Date,
        defaults: UserDefaults = .standard
    ) {
        self.runID = runID
        self.store = store
        self.cards = cards
        self.vehicle = vehicle
        self.date = date
        self.defaults = defaults
    }

    func load() async {
        shopName = defaults.string(forKey: Self.shopKey) ?? ""
        technician = defaults.string(forKey: Self.technicianKey) ?? ""
        let state = try? await store.state(for: runID)
        repairOrder = state?.scope?.repairOrderNumber ?? ""
        odometer = state?.odometer ?? ""
    }

    /// Remembers what was typed and writes the PDF to a temporary file.
    func makePDF() async -> URL? {
        guard !isMaking else { return nil }
        isMaking = true
        defer { isMaking = false }
        errorMessage = nil
        defaults.set(shopName, forKey: Self.shopKey)
        defaults.set(technician, forKey: Self.technicianKey)
        let ro = repairOrder.trimmingCharacters(in: .whitespacesAndNewlines)
        let miles = odometer.trimmingCharacters(in: .whitespacesAndNewlines)
        // A failure here only means retyping next time.
        _ = try? await store.update(runID) { state in
            var scope = state.scope ?? InspectionScope()
            scope.repairOrderNumber = ro.isEmpty ? nil : ro
            state.scope = scope
            state.odometer = miles.isEmpty ? nil : miles
        }

        let document = ShopDocument.make(
            header: ShopHeader(shopName: shopName, technician: technician, repairOrder: ro, odometer: miles),
            dateText: date.formatted(date: .abbreviated, time: .shortened),
            vehicle: vehicle,
            findings: cards.map {
                ShopFinding(
                    id: $0.id, severity: $0.severity, component: $0.component, measurement: $0.measuredValue,
                    summary: $0.customerSummary, transcript: $0.transcript, troubleCodes: $0.troubleCodes)
            })
        let photos = Dictionary(cards.compactMap { card in card.imageURL.map { (card.id, $0) } }) { first, _ in first }
        let data = ShopPDFRenderer.render(document, photos: photos)
        do {
            let folder = URL.temporaryDirectory.appendingPathComponent("ShopPDF", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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

    private struct SharedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("This job") {
                    field("Repair order number", $model.repairOrder, id: "share.repairOrder")
                    field("Odometer", $model.odometer, id: "share.odometer")
                }
                Section("Remembered on this phone") {
                    field("Shop name", $model.shopName, id: "share.shopName")
                    field("Your name", $model.technician, id: "share.technician")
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
                .disabled(model.isMaking)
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
        .task { await model.load() }
        .sheet(item: $file) { file in
            ActivityView(url: file.url)
        }
    }

    private func field(_ title: String, _ text: Binding<String>, id: String) -> some View {
        TextField(title, text: text)
            .autocorrectionDisabled()
            .accessibilityIdentifier(id)
    }
}

/// The system share sheet: Messages, Mail, AirDrop, Files.
private struct ActivityView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
