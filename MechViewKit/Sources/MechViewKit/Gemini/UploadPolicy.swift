import Foundation

/// The 47 h Files API freshness rule (files expire at 48 h; SPEC section 6.1). Pure.
public enum UploadPolicy {
    public static let staleAfter: TimeInterval = 47 * 3600

    /// Time rule only: whether the record is still young enough to reuse.
    public static func isFresh(_ record: UploadRecord, now: Date) -> Bool {
        now.timeIntervalSince(record.uploadedAt) < staleAfter
    }
}
