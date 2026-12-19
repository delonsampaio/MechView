import Testing
import MechViewKit

struct SmokeTests {
    /// Proves the test target links MechViewKit and the app target's tests can use its symbols.
    @Test func testTargetLinksMechViewKit() {
        #expect(ImportPolicy.check(durationSeconds: 30, fileBytes: 1_000, freeBytes: 1_000_000) == .ok)
        #expect(ImportPolicy.check(durationSeconds: 0.5, fileBytes: 1_000, freeBytes: 1_000_000) == .tooShort)
    }
}
