import Foundation

/// Import checks (SPEC section 5.2): reject under 1 s, warn over 3 minutes,
/// and require free space for the copy plus the 720p export.
public enum ImportPolicy {
    public enum Verdict: Sendable, Equatable {
        case ok, tooShort, longWarning, notEnoughSpace
    }

    public static let minimumSeconds = 1.0
    public static let warningSeconds = 180.0
    public static let requiredSpaceFactor: Double = 2.5

    public static func check(durationSeconds: Double, fileBytes: Int64, freeBytes: Int64) -> Verdict {
        if Double(freeBytes) < Double(fileBytes) * requiredSpaceFactor { return .notEnoughSpace }
        if !(durationSeconds >= minimumSeconds) { return .tooShort }
        if durationSeconds > warningSeconds { return .longWarning }
        return .ok
    }
}
