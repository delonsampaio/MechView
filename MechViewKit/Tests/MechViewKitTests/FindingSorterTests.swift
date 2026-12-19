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
        let input = [finding("a", at: 5), finding("b", at: 5), finding("c", at: 5)]
        #expect(FindingSorter.sorted(input).map(\.id) == ["a", "b", "c"])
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
