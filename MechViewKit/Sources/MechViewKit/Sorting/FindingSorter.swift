import Foundation

/// Deterministic client-side ordering and ID assignment for findings (SPEC §5.2, §8).
/// The model's own order and `id` values are never trusted.
public enum FindingSorter {
    /// Red, then yellow, then green; within a severity safety, reliability, maintenance;
    /// ties break by `timestampSeconds`, then by input order. Non-finite timestamps (NaN, ±infinity)
    /// compare as 0 so the comparison is a valid strict weak ordering; the findings are returned unchanged.
    public static func sorted(_ f: [Finding]) -> [Finding] {
        stableSorted(f) { a, b in
            if a.severity != b.severity { return rank(a.severity) < rank(b.severity) }
            if a.category != b.category { return rank(a.category) < rank(b.category) }
            return sortKey(a.timestampSeconds) < sortKey(b.timestampSeconds)
        }
    }

    /// Clamps timestamps (non-finite values and negatives to 0, and to `videoDuration` when given),
    /// orders by timestamp (input order breaks ties) and replaces every `id` with
    /// `f1`, `f2`, ... so IDs are always unique and filename-safe.
    public static func assigningIDs(_ f: [Finding], videoDuration: Double?) -> [Finding] {
        let clamped = f.map { finding -> Finding in
            var copy = finding
            copy.timestampSeconds = clamp(finding.timestampSeconds, duration: videoDuration)
            return copy
        }
        let ordered = stableSorted(clamped) { $0.timestampSeconds < $1.timestampSeconds }
        return ordered.enumerated().map { index, finding in
            var copy = finding
            copy.id = "f\(index + 1)"
            return copy
        }
    }

    /// +infinity still clamps to a known finite duration; anything non-finite that is left is 0.
    private static func clamp(_ t: Double, duration: Double?) -> Double {
        var value = t.isNaN ? 0 : max(t, 0)
        if let duration, duration.isFinite { value = min(value, max(duration, 0)) }
        return value.isFinite ? value : 0
    }

    private static func sortKey(_ t: Double) -> Double {
        t.isFinite ? t : 0
    }

    private static func rank(_ s: Severity) -> Int {
        switch s {
        case .red: 0
        case .yellow: 1
        case .green: 2
        }
    }

    private static func rank(_ c: FindingCategory) -> Int {
        switch c {
        case .safety: 0
        case .reliability: 1
        case .maintenance: 2
        }
    }

    /// Sorts with the original index as the final tie-break, so equal elements keep input order.
    private static func stableSorted(
        _ items: [Finding],
        by areInIncreasingOrder: (Finding, Finding) -> Bool
    ) -> [Finding] {
        items.enumerated()
            .sorted { lhs, rhs in
                if areInIncreasingOrder(lhs.element, rhs.element) { return true }
                if areInIncreasingOrder(rhs.element, lhs.element) { return false }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}
