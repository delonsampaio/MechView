import MechViewKit
import SwiftUI

struct ReportView: View {
    @State var model: ReportViewModel
    /// Builds the run's vehicle model. Called once, in `.task`, so a re-render of the parent never
    /// allocates throwaway models.
    let makeVehicleModel: @MainActor () -> VehicleViewModel
    /// Where the run's state (and so its original video) lives.
    let store: any InspectionStore
    /// Builds the VIN scan model from the run's original video URL and duration (through `RunScanSource`).
    let makeScanModel: @MainActor (URL?, Double?) -> VINScanViewModel
    /// Builds the full-screen photo viewer, starting on the given finding.
    let makePhotoViewer: @MainActor ([ReportSection], String) -> PhotoViewerModel
    /// The run just finished: look for a VIN in the video once, in the background.
    let searchesForVINOnOpen: Bool
    let onAutoSearchStarted: () -> Void
    @State private var vehicle: VehicleViewModel?
    @State private var scanSource: RunScanSource?
    @State private var showsVehicleSheet = false
    @State private var viewer: PhotoViewerModel?
    @State private var editor: EditFindingViewModel?
    @State private var share: SharePDFViewModel?
    @State private var vehicleLoaded = false
    /// The scroll view's height, so a tall portrait photo can be capped to a share of the screen.
    @State private var containerHeight: CGFloat = 0
    /// Lets a count tile jump to its section.
    @State private var position = ScrollPosition()

    init(
        model: ReportViewModel,
        store: any InspectionStore,
        makeVehicleModel: @escaping @MainActor () -> VehicleViewModel,
        makeScanModel: @escaping @MainActor (URL?, Double?) -> VINScanViewModel,
        makePhotoViewer: @escaping @MainActor ([ReportSection], String) -> PhotoViewerModel,
        searchesForVINOnOpen: Bool = false,
        onAutoSearchStarted: @escaping () -> Void = {}
    ) {
        _model = State(initialValue: model)
        self.store = store
        self.makeVehicleModel = makeVehicleModel
        self.makeScanModel = makeScanModel
        self.makePhotoViewer = makePhotoViewer
        self.searchesForVINOnOpen = searchesForVINOnOpen
        self.onAutoSearchStarted = onAutoSearchStarted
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
                    .padding(16)
                    .frame(maxWidth: .infinity)
                } else {
                    loadedContent
                }
            }
        }
        .scrollPosition($position)
        .background(Color(.systemGroupedBackground))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { containerHeight = $0 }
        .navigationTitle("Report")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.phase == .loaded {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Share PDF", systemImage: "square.and.arrow.up") {
                        share = SharePDFViewModel(
                            runID: model.runID, store: store, cards: model.sections.flatMap(\.cards),
                            vehicle: vehicle?.record, date: model.inspectionDate ?? .now)
                    }
                    .accessibilityIdentifier("report.share")
                }
            }
        }
        .sheet(item: $share) { model in
            SharePDFSheet(model: model, onClose: { share = nil })
        }
        .task {
            // Consumed at the first load attempt, so a report left early or one that fails to load is never
            // searched later from Home. The value read here is what this run of the task acts on.
            let fresh = searchesForVINOnOpen
            if fresh { onAutoSearchStarted() }
            let current = vehicle ?? makeVehicleModel()
            vehicle = current
            let source = scanSource ?? RunScanSource(runID: model.runID, store: store, makeScanModel: makeScanModel)
            scanSource = source
            // The report, the scan's video info and the vehicle load side by side. A vehicle load cut short by
            // leaving the screen is not counted, so it runs again when the view comes back (so does the scan's).
            async let report: Void = model.load()
            async let scanInfo: Void = source.resolve()
            if !vehicleLoaded {
                await current.load()
                if !Task.isCancelled { vehicleLoaded = true }
            }
            await report
            await scanInfo
            // A run that just finished: search its video for a VIN once. Results wait in memory for review.
            if VINScanViewModel.shouldSearchAutomatically(
                fresh: fresh, reportLoaded: model.phase == .loaded, cancelled: Task.isCancelled),
               let scan = source.scan {
                await scan.searchVideoAutomatically(hasSavedVIN: current.savedVIN != nil)
                // One clean VIN goes into the card and is looked up, as if typed. Never over a VIN the mechanic
                // has typed or saved meanwhile, and not when they already left.
                if !Task.isCancelled, current.savedVIN == nil, current.vinText.isEmpty, current.phase != .checking,
                   let vin = scan.takeVINToLoad() {
                    current.vinText = vin
                    await current.lookUp()
                }
            }
        }
        // The search belongs to this screen: leaving it stops the search. (The sheet has its own dismiss; this
        // is the report itself, not the sheet content, so the camera cover does not fire it.)
        .onDisappear { scanSource?.scan?.cancel() }
        .fullScreenCover(item: $viewer) { model in
            PhotoViewer(model: model, onClose: { viewer = nil })
        }
        .alert(
            model.actionError ?? "",
            isPresented: Binding(get: { model.actionError != nil }, set: { if !$0 { model.actionError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        }
        .sheet(item: $editor) { model in
            EditFindingView(model: model, onClose: { editor = nil })
        }
        // A scan stops when the sheet closes. Not `.onDisappear`: that also fires while the camera is on screen.
        // Once a car is looked up, typed or read by itself, the list of possible VINs has done its job.
        .onChange(of: vehicle?.record?.vehicle?.vin) { _, vin in
            if vin != nil { scanSource?.scan?.dismissCandidates() }
        }
        .sheet(isPresented: $showsVehicleSheet, onDismiss: {
            scanSource?.scan?.cancel()
            if vehicle?.record?.vehicle != nil { scanSource?.scan?.dismissCandidates() }
        }) {
            if let vehicle {
                VehicleSheet(
                    vehicle: vehicle, scan: scanSource?.scan,
                    onPick: { vehicle.vinText = $0 },
                    onDone: { showsVehicleSheet = false })
            }
        }
    }

    @ViewBuilder
    private var vehicleCard: some View {
        if let vehicle {
            VehicleReportCard(vehicle: vehicle, scan: scanSource?.scan, onOpen: {
                showsVehicleSheet = true
                // A state read that failed earlier is tried again, so Find VIN in video can still appear.
                Task { await scanSource?.resolve() }
            })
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

    @ViewBuilder
    private var removedList: some View {
        if !model.removed.isEmpty {
            // No identifier on the group: it would replace the Restore buttons' own.
            DisclosureGroup("Removed (\(model.removed.count))") {
                ForEach(model.removed) { card in
                    HStack {
                        Text(card.component)
                        Spacer()
                        Button("Restore") { Task { await model.restore(card.id) } }
                            .accessibilityLabel("Restore \(card.component)")
                            .accessibilityIdentifier("report.restore")
                    }
                    .padding(.top, 8)
                }
            }
        }
    }

    /// A portrait photo would take over the screen; it gets at most this much. No cap until the height is known.
    private var maxPhotoHeight: CGFloat {
        containerHeight > 0 ? containerHeight * Self.photoHeightShare : .infinity
    }
    static let photoHeightShare: CGFloat = 0.35

    private var loadedContent: some View {
        LazyVStack(alignment: .leading, spacing: 16, pinnedViews: []) {
            if let date = model.inspectionDate {
                Text("Inspected \(date.formatted(date: .long, time: .omitted))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("report.date")
            }
            vehicleCard
            CountsHeader(counts: model.counts) { severity in
                withAnimation { position.scrollTo(id: severity, anchor: .top) }
            }
            droppedNote
            ForEach(model.sections) { section in
                Text("\(section.severity.label) (\(section.cards.count))")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("report.section.\(section.severity.rawValue)")
                    .id(section.severity)
                ForEach(section.cards) { card in
                    FindingCardView(
                        card: card, maxPhotoHeight: maxPhotoHeight,
                        onOpenPhoto: { viewer = makePhotoViewer(model.sections, card.id) },
                        onEdit: { editor = model.makeEditor(for: card.id) })
                }
            }
            removedList
        }
        .scrollTargetLayout()
        .padding(16)
    }
}

private struct CountsHeader: View {
    let counts: [SeverityCount]
    let onSelect: (Severity) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Three tiles side by side normally; stacked at accessibility sizes so no label truncates.
    private var layout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
    }

    var body: some View {
        layout {
            ForEach(counts, id: \.severity) { entry in
                Button { onSelect(entry.severity) } label: {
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
                .buttonStyle(.plain)
                // An empty section has nowhere to jump to.
                .allowsHitTesting(entry.count > 0)
                .accessibilityIdentifier("report.count.\(entry.severity.rawValue)")
            }
        }
        // Contain, or this identifier would replace the tiles' own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("report.header")
    }
}

private struct FindingCardView: View {
    let card: ReportCard
    /// The tallest the photo may be (portrait frames are otherwise ~70% of the screen).
    let maxPhotoHeight: CGFloat
    let onOpenPhoto: () -> Void
    let onEdit: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            band
            VStack(alignment: .leading, spacing: 12) {
                Text(card.customerSummary)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                image
                if card.showsNoArrowNote {
                    Text("Photo shown without an arrow.")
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
                if card.isEdited {
                    Label("Edited", systemImage: "pencil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("report.edited")
                }
            }
            .padding(14)
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("report.card")
    }

    private var band: some View {
        // Icon, the text stacked, then Edit, all centred on each other; Edit drops below at accessibility sizes.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return layout {
            Image(systemName: card.severity.systemImage)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.severity.label).font(.caption.weight(.bold))
                Text(card.component)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let measured = card.measuredValue {
                    Text("Measured: \(measured)").font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onEdit) {
                Text("Edit")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .padding(.horizontal, 14)
                    .frame(minWidth: 44, minHeight: 36)
                    .background(Color(.systemBackground), in: Capsule())
                    // The tap area is taller than the pill.
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit \(card.component)")
            .accessibilityIdentifier("report.edit")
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
            Button(action: onOpenPhoto) {
                photo(url)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open photo of \(card.component)")
            .accessibilityIdentifier("report.photo")
        }
    }

    private func photo(_ url: URL) -> some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFit()
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(.black.opacity(0.6), in: Circle())
                            .padding(6)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: maxPhotoHeight)
            case .failure:
                EmptyView()
            default:
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
