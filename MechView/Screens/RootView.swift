import SwiftUI

/// The `NavigationStack` root: Home, with typed destinations for Processing and Report.
struct RootView: View {
    let environment: AppEnvironment

    @State private var path: [Route] = []
    @State private var home: HomeViewModel
    @State private var showsPlayground = false
    @State private var camera: BayCameraViewModel?
    @State private var hasPendingRecording = false

    init(environment: AppEnvironment) {
        self.environment = environment
        _home = State(initialValue: HomeViewModel(
            store: environment.store,
            pipeline: environment.pipeline,
            configProvider: environment.configProvider,
            keyProblem: environment.keyProblem))
    }

    var body: some View {
        NavigationStack(path: $path) {
            HomeView(
                model: home, navigate: { path.append($0) }, onOpenPlayground: { showsPlayground = true },
                onRecord: environment.makeRecorder.map { make in { openCamera(make()) } },
                hasPendingRecording: hasPendingRecording)
                .onAppear { hasPendingRecording = environment.pendingRecording.hasRecording }
                .navigationDestination(for: Route.self) { route in
                    destination(for: route)
                }
        }
        .fullScreenCover(item: $camera, onDismiss: {
            hasPendingRecording = environment.pendingRecording.hasRecording
        }) { model in
            BayCameraView(
                model: model,
                onClose: { camera = nil },
                onStarted: {
                    camera = nil
                    path.append(.processing($0))
                })
        }
        .sheet(isPresented: $showsPlayground) {
            PlaygroundView(
                model: PlaygroundViewModel(
                    store: environment.store,
                    pipeline: environment.pipeline,
                    client: environment.client,
                    configStore: environment.playgroundConfig,
                    redactor: environment.redactor),
                onDone: { showsPlayground = false })
        }
    }

    private func openCamera(_ recorder: any BayRecorder) {
        let home = home
        camera = BayCameraViewModel(
            recorder: recorder, store: environment.pendingRecording,
            importRecording: { await home.importRecording($0) },
            idleTimer: SystemIdleTimer())
    }

    @ViewBuilder
    private func destination(for route: Route) -> some View {
        switch route {
        case .processing(let id):
            ProcessingView(
                model: RunViewModel(
                    runID: id,
                    store: environment.store,
                    pipeline: environment.pipeline,
                    configProvider: environment.configProvider,
                    idleTimer: SystemIdleTimer(),
                    redactor: environment.redactor),
                onFinished: {
                    environment.freshRuns.markFinished($0)
                    showReport($0, replacing: route)
                },
                onOpenReport: { showReport($0, replacing: nil) })
        case .report(let id):
            ReportView(
                model: ReportViewModel(
                    runID: id, store: environment.store, pipeline: environment.pipeline,
                    redactor: environment.redactor),
                store: environment.store,
                makeVehicleModel: {
                    VehicleViewModel(runID: id, store: environment.store, provider: environment.vehicleProvider)
                },
                makeScanModel: { url, seconds in
                    environment.makeScanModel(originalVideoURL: url, durationSeconds: seconds)
                },
                makePhotoViewer: { sections, startID in
                    environment.makePhotoViewerModel(runID: id, sections: sections, startID: startID)
                },
                searchesForVINOnOpen: environment.freshRuns.contains(id),
                onAutoSearchStarted: { environment.freshRuns.consume(id) })
        }
    }

    /// The finished Processing screen is replaced by the report, so Back returns to Home.
    private func showReport(_ id: UUID, replacing route: Route?) {
        path = RootNavigation.pushingReport(id, onto: path, replacing: route)
    }
}
