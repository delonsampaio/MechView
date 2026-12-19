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
    /// One frame period in seconds; the last decodable time sits this far before the end.
    var frameInterval: Double = 1.0 / 30.0

    /// The one place the generator is configured, so a test can assert the settings.
    static func makeGenerator(asset: AVAsset) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        // Fits inside a square box, keeping the aspect ratio, so the long edge is at most 1600 px.
        generator.maximumSize = CGSize(width: maxLongEdge, height: maxLongEdge)
        return generator
    }

    func jpegFrame(atSeconds seconds: Double) async throws -> Data {
        // No frame starts at PTS == duration, and zero tolerance cannot fall back to a neighbour,
        // so the upper bound is the last decodable time, one frame before the end.
        let lastDecodable = max(0, durationSeconds - frameInterval)
        let clamped = seconds.isNaN ? 0 : min(max(seconds, 0), lastDecodable)
        let generator = Self.makeGenerator(asset: AVURLAsset(url: url))
        let image: CGImage
        do {
            image = try await generator.image(at: CMTime(seconds: clamped, preferredTimescale: 600)).image
        } catch where clamped >= durationSeconds - 2 * frameInterval {
            // Near the end the container can end later than the last sample: retry a few frames earlier.
            let earlier = max(0, durationSeconds - 3 * frameInterval)
            image = try await generator.image(at: CMTime(seconds: earlier, preferredTimescale: 600)).image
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

struct FrameExtractorFactory: FrameSourceFactory {
    func frames(for originalURL: URL) async throws -> FrameProviding {
        let asset = AVURLAsset(url: originalURL)
        let duration = try await VideoFile.loadDuration(of: originalURL)
        var frameRate: Float = 0
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            frameRate = try await track.load(.nominalFrameRate)
        }
        return FrameExtractor(
            url: originalURL, durationSeconds: duration,
            frameInterval: frameRate > 0 ? 1.0 / Double(frameRate) : 1.0 / 30.0)
    }
}
