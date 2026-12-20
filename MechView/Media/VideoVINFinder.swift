import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import MechViewKit

/// Looks for a VIN in the frames of the ORIGINAL walkaround video. Frames and recognized text stay in
/// memory only: nothing is written, logged or put in an error.
///
/// Frames are decoded one at a time with `AVAssetImageGenerator.image(at:)`, and the next one is not requested
/// until the previous one has been read. `images(for:)` is deliberately not used: it may decode ahead of its
/// consumer, which would hold many large frames (up to 240 of them, 4K) in memory at once.
protocol VideoVINFinding: Sendable {
    func find(
        in url: URL, durationSeconds: Double,
        progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void
    ) async throws -> [VINCandidate]
}

struct VideoVINFinder: VideoVINFinding {
    /// At most this many frames are read, however long the video is.
    static let maxFrames = 240
    /// One frame every half second through the middle of the video.
    static let stepSeconds = 0.5
    /// The mechanic often shows the VIN plate or sticker right at the start or end of the walkaround, and a plate
    /// is only sharp and clean of stray neighbouring characters for a fraction of a second: sample the first and
    /// last `edgeSeconds` more densely.
    static let edgeStepSeconds = 0.25
    static let edgeSeconds = 3.0
    /// Frames are decoded at most this large on the long edge (the VIN text needs the resolution).
    static let maximumLongEdge: CGFloat = 2560
    /// A nearby frame is fine: a walkaround VIN stays in view for longer than this.
    static let toleranceSeconds = 0.25

    /// What one requested time produced.
    enum FrameOutcome: Sendable {
        case decoded(CGImage, seconds: Double)
        case failed
    }

    let reader: any VINReading

    init(reader: any VINReading) {
        self.reader = reader
    }

    // MARK: - Sample times

    /// Every `edgeStepSeconds` through the first and last `edgeSeconds`, and every `stepSeconds` between them, up to
    /// the last decodable time (one frame before the end of the video track, via the same clamp the frame extractor
    /// uses). Never more than `maxFrames`: a long video gets a coarser middle, the dense edges stay. An unusable
    /// duration gives no times.
    static func sampleTimes(durationSeconds: Double, videoEnd: Double?, frameInterval: Double) -> [Double] {
        guard durationSeconds.isFinite, durationSeconds > 0 else { return [] }
        let last = FrameExtractor.clampedTime(
            seconds: durationSeconds, end: videoEnd ?? durationSeconds, frameInterval: frameInterval)
        let head = (0..<Int(edgeSeconds / edgeStepSeconds)).map { Double($0) * edgeStepSeconds }.filter { $0 <= last }
        let tailStart = max(edgeSeconds, last - edgeSeconds)
        var tail: [Double] = []
        var t = last
        while t >= tailStart - 1e-9 {
            tail.append(t)
            t -= edgeStepSeconds
        }
        tail.reverse()
        var middle: [Double] = []
        let span = tailStart - edgeSeconds
        let budget = maxFrames - head.count - tail.count
        if span > 0, budget > 0 {
            let step = max(stepSeconds, span / Double(budget))
            middle = (0..<budget).map { edgeSeconds + Double($0) * step }.filter { $0 < tailStart - 1e-9 }
        }
        return head + middle + tail
    }

    // MARK: - Find

    @concurrent
    func find(
        in url: URL, durationSeconds: Double,
        progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void
    ) async throws -> [VINCandidate] {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: url)
        let timing = try await VideoTrackTiming.load(from: asset)
        guard timing.hasVideoTrack else { throw MediaError.noVideoTrack }
        let seconds = Self.sampleTimes(
            durationSeconds: durationSeconds, videoEnd: timing.endSeconds, frameInterval: timing.frameInterval)
        guard !seconds.isEmpty else { return [] }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: Self.maximumLongEdge, height: Self.maximumLongEdge)
        let tolerance = CMTime(seconds: Self.toleranceSeconds, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        defer { generator.cancelAllCGImageGeneration() }

        let times = seconds.map { CMTime(seconds: $0, preferredTimescale: 600) }
        return try await scan(total: times.count, progress: progress) { index in
            do {
                let (image, actual) = try await generator.image(at: times[index])
                // Report where the picture really came from (tolerance lets it differ from the request).
                let decodedAt = actual.seconds.isFinite ? actual.seconds : seconds[index]
                return .decoded(image, seconds: decodedAt)
            } catch let cancellation as CancellationError {
                throw cancellation
            } catch {
                // A cancelled scan can surface as an AVFoundation error: still a cancellation.
                try Task.checkCancellation()
                return .failed
            }
        }
    }

    // MARK: - Scan

    /// Asks `frame` for each index in order and reads the picture before asking for the next one. A frame that
    /// failed to decode is skipped (it still counts toward progress). Reports `(0, total)` first. Stops early only on
    /// a barcode-valid VIN, or on the same VIN at tier `.textValid` or better in two frames: repeats of swapped,
    /// mapped or mismatch candidates never end the search.
    func scan(
        total: Int,
        progress: @Sendable (_ done: Int, _ total: Int) -> Void,
        frame: (_ index: Int) async throws -> FrameOutcome
    ) async throws -> [VINCandidate] {
        var perFrame: [[VINCandidate]] = []
        var trusted: [String: Int] = [:]
        progress(0, total)
        for index in 0..<total {
            try Task.checkCancellation()
            let outcome = try await frame(index)
            if case .decoded(let image, let seconds) = outcome {
                let items = try await reader.readItems(in: image, orientation: .up)
                let found = VINCandidateExtractor.candidates(from: items, source: .video(seconds: seconds))
                perFrame.append(found)
                progress(index + 1, total)
                if found.contains(where: { $0.tier == .barcodeValid }) { break }
                var seenThisFrame = Set<String>()
                var repeated = false
                for candidate in found where candidate.tier <= .textValid && seenThisFrame.insert(candidate.vin).inserted {
                    trusted[candidate.vin, default: 0] += 1
                    if trusted[candidate.vin, default: 0] >= 2 { repeated = true }
                }
                if repeated { break }
            } else {
                progress(index + 1, total)
            }
        }
        try Task.checkCancellation()
        return VINCandidateExtractor.merge(perFrame)
    }
}
