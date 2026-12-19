import SwiftUI

@main
struct MechViewApp: App {
    @State private var environment = AppEnvironment.forLaunch()

    init() {
        // A force-quit during the long-video dialog strands the picker's temp copy; clear old ones.
        Task.detached(priority: .utility) { VideoFile.removeStaleTemporaryCopies() }
    }

    var body: some Scene {
        WindowGroup {
            RootView(environment: environment)
        }
    }
}
