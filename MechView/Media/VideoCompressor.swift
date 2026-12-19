import AVFoundation
import MechViewKit

/// Exports the original to the 1280x720 upload copy (SPEC section 6.0) and checks it is upright.
struct VideoCompressor: VideoCompressing {
    static let portraitSize = CGSize(width: 720, height: 1280)
    static let landscapeSize = CGSize(width: 1280, height: 720)

    /// Skips the preset-only attempt and renders through the composition (lets a test exercise the fallback).
    var alwaysUseComposition = false

    func compress(original: URL, to destination: URL) async throws {
        let sourceDisplay = try await Self.displaySize(of: AVURLAsset(url: original))
        let expected = sourceDisplay.height > sourceDisplay.width ? Self.portraitSize : Self.landscapeSize

        if !alwaysUseComposition {
            try await export(original: original, to: destination, videoComposition: nil)
            if try await Self.displaySize(of: AVURLAsset(url: destination)) == expected { return }
        }

        // The preset did not keep the picture upright: render it explicitly at the expected size.
        try await export(original: original, to: destination, videoComposition: .upright(size: expected, source: original))
        let actual = try await Self.displaySize(of: AVURLAsset(url: destination))
        guard actual == expected else { throw MediaError.orientationNotUpright(expected: expected, actual: actual) }
    }

    private func export(original: URL, to destination: URL, videoComposition: VideoCompositionRecipe?) async throws {
        try? FileManager.default.removeItem(at: destination)
        let asset = AVURLAsset(url: original)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else {
            throw MediaError.exportSessionUnavailable
        }
        if let videoComposition {
            session.videoComposition = try await videoComposition.build(for: asset)
        }
        try await session.export(to: destination, as: .mp4)
    }

    /// Size the first video track displays at, after its `preferredTransform`, rounded to whole pixels.
    static func displaySize(of asset: AVAsset) async throws -> CGSize {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaError.noVideoTrack
        }
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let display = natural.applying(transform)
        return CGSize(width: abs(display.width).rounded(), height: abs(display.height).rounded())
    }
}

/// Describes the fallback render without holding any AVFoundation object, so it is `Sendable`.
struct VideoCompositionRecipe: Sendable {
    let size: CGSize
    let source: URL

    static func upright(size: CGSize, source: URL) -> VideoCompositionRecipe {
        VideoCompositionRecipe(size: size, source: source)
    }

    func build(for asset: AVAsset) async throws -> AVVideoComposition {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaError.noVideoTrack
        }
        let natural = try await track.load(.naturalSize)
        let preferred = try await track.load(.preferredTransform)
        let duration = try await asset.load(.duration)
        let frameRate = try await track.load(.nominalFrameRate)

        // Move the rotated picture back to the origin, then scale it to fit and centre it.
        let rotated = CGRect(origin: .zero, size: natural).applying(preferred)
        let scale = min(size.width / rotated.width, size.height / rotated.height)
        let fitted = CGSize(width: rotated.width * scale, height: rotated.height * scale)
        let transform = preferred
            .concatenating(CGAffineTransform(translationX: -rotated.minX, y: -rotated.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: (size.width - fitted.width) / 2,
                                             y: (size.height - fitted.height) / 2))

        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(transform, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        instruction.layerInstructions = [layer]

        let composition = AVMutableVideoComposition()
        composition.renderSize = size
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate > 0 ? frameRate.rounded() : 30))
        composition.instructions = [instruction]
        return composition
    }
}
