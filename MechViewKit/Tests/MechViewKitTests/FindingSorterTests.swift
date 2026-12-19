import Foundation
import Testing
@testable import MechViewKit

@Suite("FindingSorter")
struct FindingSorterTests {
    private func finding(
        _ id: String,
        _ severity: Severity = .red,
        _ category: FindingCategory = .safety,
        at t: Double = 0
    ) -> Finding {
        Finding(
            id: id, component: "c-\(id)", severity: severity, category: category,
            timestampSeconds: t, techTranscript: "t", customerSummary: "s", visualTargetHint: "h"
        )
    }

    private func timestamps(_ findings: [Finding]) -> [String: Double] {
        var result: [String: Double] = [:]
        for f in findings { result[f.component] = f.timestampSeconds }
        return result
    }

    @Test func sortsSeverityThenCategoryThenTimestamp() {
        let input = [
            finding("green-maint", .green, .maintenance, at: 1),
            finding("yellow-rel-late", .yellow, .reliability, at: 30),
            finding("red-maint", .red, .maintenance, at: 2),
            finding("red-safety-late", .red, .safety, at: 20),
            finding("yellow-safety", .yellow, .safety, at: 5),
            finding("red-safety-early", .red, .safety, at: 10),
            finding("yellow-rel-early", .yellow, .reliability, at: 3),
            finding("red-rel", .red, .reliability, at: 4),
        ]
        let ids = FindingSorter.sorted(input).map(\.id)
        #expect(ids == [
            "red-safety-early", "red-safety-late", "red-rel", "red-maint",
            "yellow-safety", "yellow-rel-early", "yellow-rel-late",
            "green-maint",
        ])
    }

    @Test func fullyEqualFindingsKeepInputOrder() {
        // 23 equal findings whose ids are deliberately not in alphabetical order.
        let ids = (0..<23).map { "n\(($0 * 7) % 23)" }
        #expect(ids != ids.sorted())
        let input = ids.map { finding($0, .yellow, .reliability, at: 5) }
        #expect(FindingSorter.sorted(input).map(\.id) == ids)
        #expect(FindingSorter.assigningIDs(input, videoDuration: nil).map(\.component) == ids.map { "c-\($0)" })
    }

    @Test func nonFiniteTimestampsSortDeterministically() {
        // Within each severity/category group the sanitized keys are distinct, so the
        // expected order does not depend on input order.
        let input = [
            finding("safe-5", .red, .safety, at: 5),
            finding("safe-nan", .red, .safety, at: .nan),
            finding("safe-2", .red, .safety, at: 2),
            finding("rel-inf", .red, .reliability, at: .infinity),
            finding("rel-1", .red, .reliability, at: 1),
            finding("y-neginf", .yellow, .safety, at: -.infinity),
            finding("y-3", .yellow, .safety, at: 3),
        ]
        let expected = ["safe-nan", "safe-2", "safe-5", "rel-inf", "rel-1", "y-neginf", "y-3"]
        let first = FindingSorter.sorted(input).map(\.id)
        #expect(first == expected)
        #expect(FindingSorter.sorted(input).map(\.id) == first)
        var rng = SeededGenerator(seed: 42)
        for _ in 0..<20 {
            #expect(FindingSorter.sorted(input.shuffled(using: &rng)).map(\.id) == expected)
        }
    }

    @Test func assigningIDsMapsInfinityToZeroWithoutDurationAndToDurationWithOne() {
        let input = [finding("inf", at: .infinity), finding("ok", at: 4)]
        let open = FindingSorter.assigningIDs(input, videoDuration: nil)
        #expect(timestamps(open) == ["c-inf": 0, "c-ok": 4])
        let bounded = FindingSorter.assigningIDs(input, videoDuration: 60)
        #expect(timestamps(bounded) == ["c-inf": 60, "c-ok": 4])
        let negInf = FindingSorter.assigningIDs([finding("n", at: -.infinity)], videoDuration: nil)
        #expect(negInf[0].timestampSeconds == 0)
    }

    @Test func sortedHandlesEmptyInput() {
        #expect(FindingSorter.sorted([]).isEmpty)
    }

    @Test func assigningIDsIsTimestampOrderedAndIgnoresModelIDs() {
        let input = [
            finding("x", at: 30),
            finding("x", at: 5),
            finding("../evil", at: 12),
        ]
        let result = FindingSorter.assigningIDs(input, videoDuration: 60)
        #expect(result.map(\.id) == ["f1", "f2", "f3"])
        #expect(result.map(\.timestampSeconds) == [5, 12, 30])
        #expect(result.map(\.component) == ["c-x", "c-../evil", "c-x"])
    }

    @Test func assigningIDsKeepsInputOrderForEqualTimestamps() {
        let input = [finding("a", at: 7), finding("b", at: 7)]
        let result = FindingSorter.assigningIDs(input, videoDuration: nil)
        #expect(result.map(\.component) == ["c-a", "c-b"])
        #expect(result.map(\.id) == ["f1", "f2"])
    }

    @Test func clampsOddTimestamps() {
        let input = [
            finding("neg", at: -3),
            finding("big", at: 999),
            finding("nan", at: .nan),
            finding("ok", at: 10),
        ]
        let clamped = FindingSorter.assigningIDs(input, videoDuration: 60)
        #expect(timestamps(clamped) == ["c-neg": 0, "c-big": 60, "c-nan": 0, "c-ok": 10])
        #expect(clamped.map(\.component) == ["c-neg", "c-nan", "c-ok", "c-big"])
        #expect(clamped.map(\.id) == ["f1", "f2", "f3", "f4"])

        let unbounded = FindingSorter.assigningIDs(input, videoDuration: nil)
        let byComponent = timestamps(unbounded)
        #expect(byComponent["c-neg"] == 0)
        #expect(byComponent["c-nan"] == 0)
        #expect(byComponent["c-big"] == 999)
        #expect(byComponent["c-ok"] == 10)
    }
}

/// Seeded generator so shuffled inputs are reproducible.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
