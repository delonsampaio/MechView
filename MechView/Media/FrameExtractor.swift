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
        let clamped = seconds.isNaN ? 0 : min(max(seconds, 0), durationSeconds)
        let generator = Self.makeGenerator(asset: AVURLAsset(url: url))
        let (image, _) = try await generator.image(at: CMTime(seconds: clamped, preferredTimescale: 600))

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
        FrameExtractor(url: originalURL, durationSeconds: try await VideoFile.loadDuration(of: originalURL))
    }
}
