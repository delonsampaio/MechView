import CoreGraphics
import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import MechView

/// Builds test images in memory only (nothing is written to disk).
enum VINTestImages {
    static func cgImage(width: Int, height: Int, gray: CGFloat = 0.6) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: max(1, width / 4), height: max(1, height / 4)))
        return context.makeImage()!
    }

    /// A JPEG in memory with the given EXIF orientation.
    static func jpeg(width: Int, height: Int, orientation: UInt32 = 1) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImageDestinationLossyCompressionQuality: 0.5,
        ]
        CGImageDestinationAddImage(destination, cgImage(width: width, height: height), properties as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

/// Records whether the decode ran on the main thread.
final class ThreadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []
    func record() { lock.withLock { values.append(pthread_main_np() != 0) } }
    var sawMainThread: [Bool] { lock.withLock { values } }
}

struct VINPhotoLoaderTests {
    @Test func exifOrientationSixIsReturnedAsRightWithoutRotatingThePixels() throws {
        let data = VINTestImages.jpeg(width: 40, height: 20, orientation: 6)
        let (image, orientation) = try VINPhotoLoader.load(data)
        #expect(orientation == .right)
        // No transform: the pixels keep the stored (sensor) layout; Vision gets the orientation instead.
        #expect(image.width == 40)
        #expect(image.height == 20)
    }

    @Test func anUprightPhotoIsUp() throws {
        let (_, orientation) = try VINPhotoLoader.load(VINTestImages.jpeg(width: 30, height: 30))
        #expect(orientation == .up)
    }

    @Test func aFortyEightMegapixelPhotoIsDownscaledOffTheMainThread() async throws {
        let data = VINTestImages.jpeg(width: 8000, height: 6000)
        let probe = ThreadProbe()
        let loaded = try await MainActor.run {
            // Started from the main actor on purpose: the decode must still leave it.
            Task { try await VINPhotoLoader.loadOffMain(data, probe: { probe.record() }) }
        }.value
        #expect(max(loaded.image.width, loaded.image.height) <= 3072)
        #expect(max(loaded.image.width, loaded.image.height) >= 3000)
        #expect(probe.sawMainThread == [false])
    }

    @Test func garbageDataThrowsUnreadableImage() {
        #expect(throws: VINScanError.unreadableImage) {
            _ = try VINPhotoLoader.load(Data("not an image at all".utf8))
        }
        #expect(throws: VINScanError.unreadableImage) {
            _ = try VINPhotoLoader.load(Data())
        }
    }

    @Test func cameraImageKeepsItsOrientationAndIsDownscaled() {
        let source = VINTestImages.cgImage(width: 4000, height: 3000)
        let photo = UIImage(cgImage: source, scale: 1, orientation: .right)
        let (image, orientation) = VINPhotoLoader.prepare(photo, maxPixel: 3072)
        #expect(orientation == .right)
        #expect(image.width == 3072)
        #expect(image.height == 2304)
    }

    @Test func aSmallCameraImageIsPassedThrough() {
        let photo = UIImage(cgImage: VINTestImages.cgImage(width: 100, height: 50), scale: 1, orientation: .leftMirrored)
        let (image, orientation) = VINPhotoLoader.prepare(photo, maxPixel: 3072)
        #expect(orientation == .leftMirrored)
        #expect(image.width == 100)
        #expect(image.height == 50)
    }
}
