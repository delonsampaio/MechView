import Foundation
import Testing
@testable import MechView

struct InfoPlistTests {
    /// The tests run inside the app (TEST_HOST), so `Bundle.main` is the built app with the merged Info.plist.
    @Test func theAppDescribesItsCameraUse() {
        let text = Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") as? String
        #expect(text == "MechView uses the camera to photograph vehicle VIN labels and record inspection videos.")
    }
}
