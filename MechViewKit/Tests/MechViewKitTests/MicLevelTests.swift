import Testing
@testable import MechViewKit

struct MicLevelTests {
    @Test func mapsDecibelsToTheMeter() {
        #expect(MicLevel.fraction(decibels: -160) == 0)
        #expect(MicLevel.fraction(decibels: -50) == 0)
        #expect(MicLevel.fraction(decibels: -25) == 0.5)
        #expect(MicLevel.fraction(decibels: 0) == 1)
        #expect(MicLevel.fraction(decibels: 6) == 1)
        #expect(MicLevel.fraction(decibels: -.infinity) == 0)
        #expect(MicLevel.fraction(decibels: .nan) == 0)
    }
}
