import CoreGraphics
import Foundation
import ImageIO
import UIKit

/// Why a VIN scan could not start. Carries no image data, path or recognized text.
enum VINScanError: Error, Equatable {
    case unreadableImage
}

/// Turns a picked photo (encoded bytes) or a camera image into a bounded `CGImage` plus its orientation, for
/// `VINReading`. Everything stays in memory: nothing is written to disk, logged or put in an error.
///
/// The pixels are never rotated: the EXIF / `UIImage` orientation is returned separately and handed to Vision,
/// which is cheaper than redrawing a 48 MP photo upright.
enum VINPhotoLoader {
    /// Long-edge cap. A door-jamb VIN stays readable well below this; a 48 MP photo would be 8064 px.
    static let defaultMaxPixel = 3072

    struct Loaded: Sendable {
        let image: CGImage
        let orientation: CGImagePropertyOrientation
    }

    /// Decodes `data` (JPEG, HEIC, PNG...) into a thumbnail no larger than `maxPixel` on the long edge.
    /// Synchronous and nonisolated: call it through `loadOffMain` from the main actor.
    nonisolated static func load(
        _ data: Data, maxPixel: Int = defaultMaxPixel
    ) throws -> (CGImage, CGImagePropertyOrientation) {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              CGImageSourceGetCount(source) > 0
        else { throw VINScanError.unreadableImage }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)
            .flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let longEdge = max(width, height)
        // Never ask for more than the photo has (a small photo is not upscaled).
        let target = longEdge > 0 ? min(maxPixel, longEdge) : maxPixel

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
            // No transform: the orientation goes to Vision instead.
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
        else { throw VINScanError.unreadableImage }
        return (image, orientation)
    }

    /// `load` on the cooperative pool, never on the main actor. `probe` runs just before the decode (tests use
    /// it to check the thread).
    @concurrent
    static func loadOffMain(
        _ data: Data, maxPixel: Int = defaultMaxPixel, probe: (@Sendable () -> Void)? = nil
    ) async throws -> Loaded {
        try Task.checkCancellation()
        probe?()
        let (image, orientation) = try load(data, maxPixel: maxPixel)
        try Task.checkCancellation()
        return Loaded(image: image, orientation: orientation)
    }

    /// A camera `UIImage` as a `CGImage` no larger than `maxPixel`, plus its orientation (never re-encoded,
    /// never rotated). An image without a bitmap (`cgImage == nil`) is drawn upright and returned as `.up`.
    nonisolated static func prepare(_ image: UIImage, maxPixel: Int) -> (CGImage, CGImagePropertyOrientation) {
        if let bitmap = image.cgImage {
            return (downscaled(bitmap, maxPixel: maxPixel), orientation(of: image.imageOrientation))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let bitmap = rendered.cgImage else {
            // Nothing drawable: a 1x1 blank image reads as "no VIN", never a crash.
            return (blank(), .up)
        }
        return (downscaled(bitmap, maxPixel: maxPixel), .up)
    }

    /// `prepare` on the cooperative pool, never on the main actor.
    @concurrent
    static func prepareOffMain(_ image: UIImage, maxPixel: Int = defaultMaxPixel) async throws -> Loaded {
        try Task.checkCancellation()
        let (bitmap, orientation) = prepare(image, maxPixel: maxPixel)
        try Task.checkCancellation()
        return Loaded(image: bitmap, orientation: orientation)
    }

    // MARK: - Helpers

    nonisolated static func orientation(of orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
    }

    /// Scales the stored pixels down (no rotation) so the long edge is at most `maxPixel`.
    private nonisolated static func downscaled(_ image: CGImage, maxPixel: Int) -> CGImage {
        let longEdge = max(image.width, image.height)
        guard maxPixel > 0, longEdge > maxPixel else { return image }
        let scale = Double(maxPixel) / Double(longEdge)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private nonisolated static func blank() -> CGImage {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        return context.makeImage()!
    }
}
