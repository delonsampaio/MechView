import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import MechViewKit

/// Looks for a VIN in the frames of the ORIGINAL walkaround video. Frames and recognized text stay in
/// memory only: nothing is written, logged or put in an error.
protocol VideoVINFinding: Sendable {
    func find(
        in url: URL, durationSeconds: Double,
        progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void
    ) async throws -> [VINCandidate]
}

struct VideoVINFinder: VideoVINFinding {
    /// At most this many frames are read, however long the video is.
    static let maxFrames = 240
    /// About one frame per second of video.
    static let stepSeconds = 1.0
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

    /// One time per second from 0 to the last decodable time (one frame before the end of the video track, via
    /// the same clamp the frame extractor uses), stretched to a coarser step when that would pass `maxFrames`.
    /// An unusable duration gives no times.
    static func sampleTimes(durationSeconds: Double, videoEnd: Double?, frameInterval: Double) -> [Double] {
        guard durationSeconds.isFinite, durationSeconds > 0 else { return [] }
        let last = FrameExtractor.clampedTime(
            seconds: durationSeconds, end: videoEnd ?? durationSeconds, frameInterval: frameInterval)
        let step = max(stepSeconds, last / Double(maxFrames - 1))
        let count = min(maxFrames, Int(last / step) + 1)
        return (0..<count).map { min(Double($0) * step, last) }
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
        let frames = generator.images(for: times).map { result -> FrameOutcome in
            switch result {
            case .success(let requestedTime, let image, _):
                return .decoded(image, seconds: requestedTime.seconds)
            case .failure:
                return .failed
            }
        }
        return try await scan(frames: frames, total: times.count, progress: progress)
    }

    // MARK: - Scan

    /// Reads the frames one at a time, in order. A frame that failed to decode is skipped (it still counts toward
    /// progress). Stops early only on a barcode-valid VIN, or on the same VIN at tier `.textValid` or better in two
    /// frames: repeats of swapped, mapped or mismatch candidates never end the search.
    func scan<Frames: AsyncSequence>(
        frames: Frames, total: Int,
        progress: @Sendable (_ done: Int, _ total: Int) -> Void
    ) async throws -> [VINCandidate] where Frames.Element == FrameOutcome, Frames.Failure == Never {
        var perFrame: [[VINCandidate]] = []
        var trusted: [String: Int] = [:]
        var done = 0
        for await outcome in frames {
            try Task.checkCancellation()
            done += 1
            if case .decoded(let image, let seconds) = outcome {
                let items = try await reader.readItems(in: image, orientation: .up)
                let found = VINCandidateExtractor.candidates(from: items, source: .video(seconds: seconds))
                perFrame.append(found)
                progress(done, total)
                if found.contains(where: { $0.tier == .barcodeValid }) { break }
                var seenThisFrame = Set<String>()
                var repeated = false
                for candidate in found where candidate.tier <= .textValid && seenThisFrame.insert(candidate.vin).inserted {
                    trusted[candidate.vin, default: 0] += 1
                    if trusted[candidate.vin, default: 0] >= 2 { repeated = true }
                }
                if repeated { break }
            } else {
                progress(done, total)
            }
        }
        try Task.checkCancellation()
        return VINCandidateExtractor.merge(perFrame)
    }
}
