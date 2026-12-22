import AVFoundation
import ImageIO
import MechViewKit
import UniformTypeIdentifiers

/// Pulls upright, downscaled JPEG stills from the original video (SPEC section 6.3).
/// Holds only a URL and a duration, so it is `Sendable`; the image generator is created per call.
struct FrameExtractor: FrameProviding {
    static let jpegQuality = 0.85
    static let maxLongEdge: CGFloat = 1600

    let url: URL
    let durationSeconds: Double
    /// End of the video track in seconds; `nil` (no video track) means the asset duration.
    var videoEndSeconds: Double?
    /// One frame period in seconds; the last decodable time sits this far before the end.
    var frameInterval: Double = 1.0 / 30.0
    /// The longest side of a returned frame; `nil` keeps the video's own size.
    var longEdgeLimit: CGFloat? = Self.maxLongEdge

    /// The one place the generator is configured, so a test can assert the settings.
    static func makeGenerator(asset: AVAsset, longEdgeLimit: CGFloat? = maxLongEdge) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        // Fits inside a square box, keeping the aspect ratio. `.zero` means no limit.
        generator.maximumSize = longEdgeLimit.map { CGSize(width: $0, height: $0) } ?? .zero
        return generator
    }

    /// The last time a frame can be asked for at zero tolerance: one frame before `end` (the video
    /// track's end). `NaN`, negative and `-inf` go to 0; times at or past the end, and `+inf`, go
    /// to the last decodable time. A missing or broken `frameInterval` counts as 1/30 s.
    static func clampedTime(seconds: Double, end: Double, frameInterval: Double) -> Double {
        let lastDecodable = end.isFinite ? max(0, end - effectiveInterval(frameInterval)) : 0
        return seconds.isNaN ? 0 : min(max(seconds, 0), lastDecodable)
    }

    private static func effectiveInterval(_ frameInterval: Double) -> Double {
        frameInterval.isFinite && frameInterval > 0 ? frameInterval : 1.0 / 30.0
    }

    /// Asks `imageAt` for the frame at `seconds` clamped into the video. A failure near the end
    /// retries once, three frames before the end (the track can end before its last sample is
    /// decodable). A failure elsewhere, and any cancellation, is thrown as is.
    static func image(
        atSeconds seconds: Double, end: Double, frameInterval: Double,
        imageAt: (CMTime) async throws -> CGImage
    ) async throws -> CGImage {
        let interval = effectiveInterval(frameInterval)
        let clamped = clampedTime(seconds: seconds, end: end, frameInterval: interval)
        do {
            return try await imageAt(CMTime(seconds: clamped, preferredTimescale: 600))
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch where !Task.isCancelled && clamped >= end - 2 * interval {
            let earlier = max(0, end - 3 * interval)
            return try await imageAt(CMTime(seconds: earlier, preferredTimescale: 600))
        }
    }

    func jpegFrame(atSeconds seconds: Double) async throws -> Data {
        // No frame starts at the end and zero tolerance cannot fall back to a neighbour, so the
        // upper bound is one frame before the end of the VIDEO track: audio can outlast the video.
        let generator = Self.makeGenerator(asset: AVURLAsset(url: url), longEdgeLimit: longEdgeLimit)
        let image = try await Self.image(
            atSeconds: seconds, end: videoEndSeconds ?? durationSeconds, frameInterval: frameInterval
        ) { time in
            try await generator.image(at: time).image
        }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil) else { throw MediaError.jpegEncodingFailed }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: Self.jpegQuality
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MediaError.jpegEncodingFailed }
        return data as Data
    }
}

/// What the video track says about where decodable frames end. The one place that reads it, shared by
/// `FrameExtractorFactory` and `VideoVINFinder`.
struct VideoTrackTiming: Equatable, Sendable {
    var hasVideoTrack = false
    /// End of the video track in seconds; `nil` when there is no video track or its end is not a usable number.
    var endSeconds: Double?
    /// One frame period in seconds (1/30 s when the track reports no frame rate).
    var frameInterval: Double = 1.0 / 30.0

    static func load(from asset: AVAsset) async throws -> VideoTrackTiming {
        var timing = VideoTrackTiming()
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            timing.hasVideoTrack = true
            let frameRate = try await track.load(.nominalFrameRate)
            if frameRate > 0 { timing.frameInterval = 1.0 / Double(frameRate) }
            let end = try await track.load(.timeRange).end.seconds
            if end.isFinite, end > 0 { timing.endSeconds = end }
        }
        return timing
    }
}

struct FrameExtractorFactory: FrameSourceFactory {
    func frames(for originalURL: URL) async throws -> FrameProviding {
        try await extractor(for: originalURL)
    }

    func extractor(for originalURL: URL) async throws -> FrameExtractor {
        let asset = AVURLAsset(url: originalURL)
        let duration = try await VideoFile.loadDuration(of: originalURL)
        let timing = try await VideoTrackTiming.load(from: asset)
        return FrameExtractor(
            url: originalURL, durationSeconds: duration, videoEndSeconds: timing.endSeconds,
            frameInterval: timing.frameInterval)
    }
}

/// Re-reads one moment of the original video at the video's own size, for the photo viewer.
protocol SharpFrameReading: Sendable {
    func sharpFrame(original: URL, atSeconds seconds: Double) async throws -> Data
}

struct SharpFrameReader: SharpFrameReading {
    func sharpFrame(original: URL, atSeconds seconds: Double) async throws -> Data {
        var extractor = try await FrameExtractorFactory().extractor(for: original)
        extractor.longEdgeLimit = nil
        return try await extractor.jpegFrame(atSeconds: seconds)
    }
}
