import SwiftUI

@main
struct MechViewApp: App {
    @State private var environment = AppEnvironment.forLaunch()

    var body: some Scene {
        WindowGroup {
            RootView(environment: environment)
        }
    }
}
