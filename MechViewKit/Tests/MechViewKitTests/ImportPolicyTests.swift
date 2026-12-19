import Testing
@testable import MechViewKit

struct ImportPolicyTests {
    private let gb: Int64 = 1_000_000_000

    @Test func importPolicyThresholds() {
        #expect(ImportPolicy.check(durationSeconds: 0.5, fileBytes: 10_000_000, freeBytes: 10 * gb) == .tooShort)
        #expect(ImportPolicy.check(durationSeconds: 200, fileBytes: 10_000_000, freeBytes: 10 * gb) == .longWarning)
        #expect(ImportPolicy.check(durationSeconds: 60, fileBytes: gb, freeBytes: 2 * gb) == .notEnoughSpace)
        #expect(ImportPolicy.check(durationSeconds: 60, fileBytes: gb, freeBytes: 3 * gb) == .ok)
    }

    @Test func boundariesAndPrecedence() {
        #expect(ImportPolicy.check(durationSeconds: 1, fileBytes: 1, freeBytes: gb) == .ok)
        #expect(ImportPolicy.check(durationSeconds: 180, fileBytes: 1, freeBytes: gb) == .ok)
        #expect(ImportPolicy.check(durationSeconds: 180.5, fileBytes: 1, freeBytes: gb) == .longWarning)
        // Exactly 2.5x free space is enough; just under is not.
        #expect(ImportPolicy.check(durationSeconds: 60, fileBytes: 1000, freeBytes: 2500) == .ok)
        #expect(ImportPolicy.check(durationSeconds: 60, fileBytes: 1000, freeBytes: 2499) == .notEnoughSpace)
        // Space is checked first, even for a too-short clip.
        #expect(ImportPolicy.check(durationSeconds: 0.5, fileBytes: gb, freeBytes: gb) == .notEnoughSpace)
        // Garbage durations are not a valid clip.
        #expect(ImportPolicy.check(durationSeconds: .nan, fileBytes: 1, freeBytes: gb) == .tooShort)
    }
}
