import Testing

struct SmokeTests {
    @Test func appTargetTestsRun() {
        #expect(1 + 1 == 2)
    }
}
