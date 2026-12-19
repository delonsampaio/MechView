import AVFoundation
import MechViewKit

/// Exports the original to the 1280x720 upload copy (SPEC section 6.0) and checks it is upright.
struct VideoCompressor: VideoCompressing {
    static let portraitSize = CGSize(width: 720, height: 1280)
    static let landscapeSize = CGSize(width: 1280, height: 720)

    /// Skips the preset-only attempt and renders through the composition (lets a test exercise the fallback).
    var alwaysUseComposition = false

    /// Test seam: renders the fallback at this size instead of the expected one (forces a failed assertion).
    var fallbackRenderSizeOverride: CGSize?

    func compress(original: URL, to destination: URL) async throws {
        _ = try await compressReportingComposition(original: original, to: destination)
    }

    /// Same as `compress`, and says whether the composition fallback had to be used.
    /// Any failure (including cancellation) removes `destination`, so a partial or wrongly oriented
    /// file can never be mistaken for a valid `compressed.mp4` on resume.
    func compressReportingComposition(original: URL, to destination: URL) async throws -> Bool {
        do {
            let sourceDisplay = try await Self.displaySize(of: AVURLAsset(url: original))

            if !alwaysUseComposition {
                try await export(original: original, to: destination, videoComposition: nil)
                let output = try await Self.displaySize(of: AVURLAsset(url: destination))
                if Self.isUpright(output: output, source: sourceDisplay) { return false }
            }

            // The preset did not keep the picture upright: render it explicitly at the expected size.
            let expected = sourceDisplay.height > sourceDisplay.width ? Self.portraitSize : Self.landscapeSize
            let renderSize = fallbackRenderSizeOverride ?? expected
            try await export(original: original, to: destination,
                             videoComposition: .upright(size: renderSize, source: original))
            let actual = try await Self.displaySize(of: AVURLAsset(url: destination))
            guard actual == expected else { throw MediaError.orientationNotUpright(expected: expected, actual: actual) }
            return true
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// Output keeps the source's orientation and its long edge stays within 1280 px.
    /// The preset keeps the aspect ratio and targets a 1280 px long edge, so a 4:3 source comes out
    /// 1280x960 (measured on iOS 27) and a small source is not upscaled; neither needs the fallback.
    static func isUpright(output: CGSize, source: CGSize) -> Bool {
        let sameOrientation = (output.height > output.width) == (source.height > source.width)
            && (output.width > output.height) == (source.width > source.height)
        return sameOrientation && max(output.width, output.height) <= portraitSize.height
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
