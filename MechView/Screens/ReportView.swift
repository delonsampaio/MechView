import MechViewKit
import SwiftUI

struct ReportView: View {
    @State var model: ReportViewModel
    /// Builds the run's vehicle model. Called once, in `.task`, so a re-render of the parent never
    /// allocates throwaway models.
    let makeVehicleModel: @MainActor () -> VehicleViewModel
    @State private var vehicle: VehicleViewModel?
    @State private var showsVehicleSheet = false
    @State private var vehicleLoaded = false

    init(model: ReportViewModel, makeVehicleModel: @escaping @MainActor () -> VehicleViewModel) {
        _model = State(initialValue: model)
        self.makeVehicleModel = makeVehicleModel
    }

    var body: some View {
        ScrollView {
            switch model.phase {
            case .loading:
                ProgressView("Loading report\u{2026}")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
            case .failed(let message):
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("report.error")
            case .loaded:
                if model.isEmpty {
                    VStack(spacing: 16) {
                        vehicleCard
                        Text(model.emptyMessage)
                            .font(.body)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("report.empty")
                        droppedNote
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                } else {
                    loadedContent
                }
            }
        }
        .navigationTitle("Report")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let current = vehicle ?? makeVehicleModel()
            vehicle = current
            // The report and the vehicle load side by side. A vehicle load cut short by leaving the
            // screen is not counted, so it runs again when the view comes back.
            async let report: Void = model.load()
            if !vehicleLoaded {
                await current.load()
                if !Task.isCancelled { vehicleLoaded = true }
            }
            await report
        }
        .sheet(isPresented: $showsVehicleSheet) {
            if let vehicle {
                VehicleSheet(vehicle: vehicle, onDone: { showsVehicleSheet = false })
            }
        }
    }

    @ViewBuilder
    private var vehicleCard: some View {
        if let vehicle {
            VehicleReportCard(vehicle: vehicle, onOpen: { showsVehicleSheet = true })
        }
    }

    @ViewBuilder
    private var droppedNote: some View {
        if let note = model.droppedNote {
            Label(note, systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("report.droppedNote")
        }
    }

    private var loadedContent: some View {
        LazyVStack(alignment: .leading, spacing: 16, pinnedViews: []) {
            if let date = model.inspectionDate {
                Text("Inspected \(date.formatted(date: .long, time: .omitted))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("report.date")
            }
            vehicleCard
            CountsHeader(counts: model.counts)
            droppedNote
            ForEach(model.sections) { section in
                ForEach(section.cards) { card in
                    FindingCardView(card: card)
                }
            }
        }
        .padding(16)
    }
}

private struct CountsHeader: View {
    let counts: [SeverityCount]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(counts, id: \.severity) { entry in
                VStack(spacing: 2) {
                    Text("\(entry.count)").font(.title.weight(.bold))
                    Text(entry.severity.label).font(.caption)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
                // A zero count is a quiet neutral tile, not a faded one: fading the text would drop it below AA.
                .foregroundStyle(entry.count == 0 ? AnyShapeStyle(.primary) : AnyShapeStyle(entry.severity.onColor))
                .background(
                    entry.count == 0 ? AnyShapeStyle(Color(.tertiarySystemFill)) : AnyShapeStyle(entry.severity.color),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityIdentifier("report.header")
    }
}

private struct FindingCardView: View {
    let card: ReportCard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            band
            VStack(alignment: .leading, spacing: 12) {
                Text(card.customerSummary)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                image
                if card.showsNoArrowNote {
                    Label("No arrow for this finding", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("Mechanic's words") {
                    Text(card.transcript)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .accessibilityIdentifier("report.transcript")
            }
            .padding(14)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("report.card")
    }

    private var band: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: card.severity.systemImage)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.component).font(.headline)
                if let measured = card.measuredValue {
                    Text("Measured: \(measured)").font(.subheadline)
                }
            }
            Spacer(minLength: 8)
            Text(card.severity.label).font(.caption.weight(.bold))
        }
        .foregroundStyle(card.severity.onColor)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(card.severity.color)
    }

    @ViewBuilder
    private var image: some View {
        if let url = card.imageURL {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                case .failure:
                    EmptyView()
                default:
                    ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityLabel("Frame showing \(card.component)")
        }
    }
}
