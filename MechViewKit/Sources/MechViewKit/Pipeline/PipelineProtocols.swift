import Foundation

/// Supplies still frames from a video. The implementation (AVFoundation) lives in the app target.
public protocol FrameProviding: Sendable {
    func jpegFrame(atSeconds: Double) async throws -> Data
    var durationSeconds: Double { get }
}

/// Exports the original video to the compressed upload copy (1280x720, SPEC section 6.0).
public protocol VideoCompressing: Sendable {
    func compress(original: URL, to: URL) async throws
}

/// Opens a `FrameProviding` for a video so no AVFoundation object crosses an isolation boundary.
public protocol FrameSourceFactory: Sendable {
    func frames(for originalURL: URL) async throws -> FrameProviding
}

/// Draws the callout arrow onto a JPEG frame. `box` is `nil` when the defect was not located.
public protocol Annotating: Sendable {
    func annotate(frameJPEG: Data, box: NormalizedBox?, severity: Severity) async throws -> Data
    /// `exact` draws the square as given (the mechanic set it); otherwise it gets some room around it.
    func annotate(frameJPEG: Data, box: NormalizedBox?, severity: Severity, exact: Bool) async throws -> Data
}

extension Annotating {
    /// For stand-ins that don't draw: exactness makes no difference to them.
    public func annotate(
        frameJPEG: Data, box: NormalizedBox?, severity: Severity, exact: Bool
    ) async throws -> Data {
        try await annotate(frameJPEG: frameJPEG, box: box, severity: severity)
    }
}
