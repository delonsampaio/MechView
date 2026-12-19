import SwiftUI

/// The `NavigationStack` root: Home, with typed destinations for Processing and Report.
struct RootView: View {
    let environment: AppEnvironment

    @State private var path: [Route] = []
    @State private var home: HomeViewModel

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
            HomeView(model: home, navigate: { path.append($0) })
                .navigationDestination(for: Route.self) { route in
                    destination(for: route)
                }
        }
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
                    idleTimer: SystemIdleTimer()),
                onFinished: { showReport($0, replacing: route) },
                onOpenReport: { showReport($0, replacing: nil) })
        case .report(let id):
            ReportView(model: ReportViewModel(runID: id, store: environment.store, pipeline: environment.pipeline))
        }
    }

    /// The finished Processing screen is replaced by the report, so Back returns to Home.
    private func showReport(_ id: UUID, replacing route: Route?) {
        if let route, path.last == route { path.removeLast() }
        path.append(.report(id))
    }
}
