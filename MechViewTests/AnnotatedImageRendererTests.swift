import CoreGraphics
import Foundation
import ImageIO
import MechViewKit
import Testing
import UIKit
@testable import MechView

/// Pixel-level checks of `AnnotatedImageRenderer` on synthetic mid-grey frames.
/// JPEG blurs colours, so every colour test uses a per-channel tolerance.
struct AnnotatedImageRendererTests {
    private static let tolerance = 40
    private static let grey = 128

    // MARK: Helpers

    /// Decoded RGBA pixels, (0,0) = top-left.
    private struct Raster {
        let width: Int
        let height: Int
        private let bytes: [UInt8]

        init(jpeg data: Data) throws {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let w = image.width, h = image.height
            var raw = [UInt8](repeating: 0, count: w * h * 4)
            let ok = raw.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(
                    data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                    bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            try #require(ok)
            width = w
            height = h
            bytes = raw
        }

        func rgb(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let o = (y * width + x) * 4
            return (Int(bytes[o]), Int(bytes[o + 1]), Int(bytes[o + 2]))
        }

        func matches(_ x: Int, _ y: Int, _ target: (r: UInt8, g: UInt8, b: UInt8)) -> Bool {
            let p = rgb(x, y)
            return abs(p.r - Int(target.r)) <= AnnotatedImageRendererTests.tolerance
                && abs(p.g - Int(target.g)) <= AnnotatedImageRendererTests.tolerance
                && abs(p.b - Int(target.b)) <= AnnotatedImageRendererTests.tolerance
        }

        func isGrey(_ x: Int, _ y: Int, tolerance: Int = 6) -> Bool {
            let p = rgb(x, y)
            return [p.r, p.g, p.b].allSatisfy { abs($0 - AnnotatedImageRendererTests.grey) <= tolerance }
        }

        /// All three channels at or below `limit`.
        func isDarkerThan(_ limit: Int, _ x: Int, _ y: Int) -> Bool {
            let p = rgb(x, y)
            return [p.r, p.g, p.b].allSatisfy { $0 < limit }
        }

        /// Pixels in `region` (clipped to the image) that are close to the severity colour.
        func coloured(_ severity: Severity, in region: CGRect) -> [CGPoint] {
            let target = AnnotatedImageRenderer.rgb(for: severity)
            let xs = max(0, Int(region.minX.rounded(.down)))...min(width - 1, Int(region.maxX.rounded(.up)))
            let ys = max(0, Int(region.minY.rounded(.down)))...min(height - 1, Int(region.maxY.rounded(.up)))
            var found: [CGPoint] = []
            for y in ys {
                for x in xs where matches(x, y, target) { found.append(CGPoint(x: x, y: y)) }
            }
            return found
        }

        var all: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
    }

    /// A solid JPEG (mid-grey unless `level` says otherwise) whose pixel size is exactly `width` x `height`,
    /// whatever the device scale.
    private static func greyFrame(width: Int, height: Int, scale: CGFloat = 1, level: Int = grey) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let size = CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 1.0) { context in
            UIColor(white: CGFloat(level) / 255, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private static func box(_ ymin: Int, _ xmin: Int, _ ymax: Int, _ xmax: Int) throws -> NormalizedBox {
        try #require(NormalizedBox(array: [ymin, xmin, ymax, xmax]))
    }

    // MARK: Tests

    struct SizeCase: CustomTestStringConvertible, Sendable {
        let width: Int
        let height: Int
        let scale: CGFloat
        var testDescription: String { "\(width)x\(height) px, input drawn at \(Int(scale))x" }
    }

    @Test(arguments: [
        SizeCase(width: 1000, height: 1000, scale: 1),
        SizeCase(width: 1000, height: 1000, scale: 3),
        SizeCase(width: 1080, height: 1920, scale: 3),
    ])
    func outputKeepsInputPixelSize(_ testCase: SizeCase) async throws {
        // The simulator's own screen scale is 3, so a renderer left at the device default would
        // produce 3x pixels here; the input frame is also built at 1x and 3x.
        let input = Self.greyFrame(width: testCase.width, height: testCase.height, scale: testCase.scale)
        let output = try await AnnotatedImageRenderer().annotate(
            frameJPEG: input, box: try Self.box(400, 400, 600, 600), severity: .red)
        let raster = try Raster(jpeg: output)
        #expect(raster.width == testCase.width)
        #expect(raster.height == testCase.height)
    }

    @Test func anExactSquareIsNotPadded() async throws {
        // The 2% room would move the left edge from x 400 to 380; its colour stroke sits about 8 px outside.
        let input = Self.greyFrame(width: 1000, height: 1000)
        let box = try Self.box(400, 400, 600, 600)
        let exact = try Raster(jpeg: try await AnnotatedImageRenderer().annotate(
            frameJPEG: input, box: box, severity: .red, exact: true))
        let padded = try Raster(jpeg: try await AnnotatedImageRenderer().annotate(
            frameJPEG: input, box: box, severity: .red))
        let red = AnnotatedImageRenderer.rgb(for: .red)
        #expect(exact.matches(392, 500, red))
        #expect(exact.isGrey(372, 500))
        #expect(padded.matches(372, 500, red))
    }

    @Test func nilBoxReturnsUnmodifiedPixels() async throws {
        let input = Self.greyFrame(width: 640, height: 480)
        let output = try await AnnotatedImageRenderer().annotate(frameJPEG: input, box: nil, severity: .yellow)
        #expect(output == input)
    }

    @Test func arrowPixelsAppearOutsideBoxButInsideImage() async throws {
        // 1000x1000, 100x100 box at the centre, drawn as a 200x200 square (400...600): all four
        // sides tie, so the arrow comes from the top.
        let input = Self.greyFrame(width: 1000, height: 1000)
        let output = try await AnnotatedImageRenderer().annotate(
            frameJPEG: input, box: try Self.box(450, 450, 550, 550), severity: .red)
        let raster = try Raster(jpeg: output)
        let boxRect = CGRect(x: 450, y: 450, width: 100, height: 100)

        // Shaft and head sit in the column above the box.
        let above = raster.coloured(.red, in: CGRect(x: 470, y: 250, width: 60, height: 140))
        #expect(above.count > 400, "expected a red arrow above the box, found \(above.count) px")

        // Nothing arrow-coloured inside the box (the outline may touch the border only).
        let interior = raster.coloured(.red, in: boxRect.insetBy(dx: 7, dy: 7))
        #expect(interior.isEmpty, "found \(interior.count) red px inside the box")

        // The other three sides stay clear, so the arrow is on the chosen side only.
        #expect(raster.coloured(.red, in: CGRect(x: 470, y: 625, width: 60, height: 300)).isEmpty)
        #expect(raster.coloured(.red, in: CGRect(x: 50, y: 470, width: 325, height: 60)).isEmpty)
        #expect(raster.coloured(.red, in: CGRect(x: 625, y: 470, width: 325, height: 60)).isEmpty)

        // Every arrow-coloured pixel above the box lies inside the image (decoded size is the input's).
        #expect(raster.width == 1000 && raster.height == 1000)
    }

    @Test func hugeBoxDrawsOutlineOnly() async throws {
        let input = Self.greyFrame(width: 1000, height: 1000)
        let output = try await AnnotatedImageRenderer().annotate(
            frameJPEG: input, box: try Self.box(20, 20, 980, 980), severity: .red)
        let raster = try Raster(jpeg: output)
        let outline = CGRect(x: 20, y: 20, width: 960, height: 960)

        // The outline exists and lies OUTSIDE the box: its colour is centred 8 px beyond each edge
        // (half of the 16 px total stroke width).
        #expect(raster.matches(500, 12, AnnotatedImageRenderer.rgb(for: .red)))
        #expect(raster.matches(500, 988, AnnotatedImageRenderer.rgb(for: .red)))
        #expect(raster.matches(12, 500, AnnotatedImageRenderer.rgb(for: .red)))
        #expect(raster.matches(988, 500, AnnotatedImageRenderer.rgb(for: .red)))

        // Outside the outline band, and just inside the box, the frame is still the original grey.
        for (x, y) in [(500, 1), (1, 500), (998, 500), (500, 998), (1, 1), (998, 998), (500, 24), (24, 500)] {
            #expect(raster.isGrey(x, y, tolerance: 14), "(\(x),\(y)) is not grey: \(raster.rgb(x, y))")
        }
        // No arrow anywhere: the only red pixels are on the outline, outside the box.
        let outer = raster.coloured(.red, in: raster.all).filter { p in
            !outline.insetBy(dx: -14, dy: -14).contains(p) || outline.contains(p)
        }
        #expect(outer.isEmpty, "found \(outer.count) red px away from the outline")
    }

    @Test(arguments: Severity.allCases)
    func severityColoursAreDistinct(_ severity: Severity) async throws {
        let input = Self.greyFrame(width: 1000, height: 1000)
        let output = try await AnnotatedImageRenderer().annotate(
            frameJPEG: input, box: try Self.box(450, 450, 550, 550), severity: severity)
        let raster = try Raster(jpeg: output)
        let own = raster.coloured(severity, in: raster.all)
        #expect(own.count > 600, "\(severity) drew only \(own.count) px of its own colour")
        for other in Severity.allCases where other != severity {
            // JPEG chroma bleed on the dark outline puts a handful of stray pixels near another colour.
            let stray = raster.coloured(other, in: raster.all).count
            #expect(stray < 40, "\(severity) frame contains \(stray) \(other) pixels")
        }
    }

    struct TipCase: CustomTestStringConvertible, Sendable {
        let name: String
        let width: Int
        let height: Int
        /// `[ymin, xmin, ymax, xmax]`
        let box: [Int]
        let severity: Severity
        var testDescription: String { name }
    }

    @Test(arguments: [
        TipCase(name: "centre box on a square", width: 1000, height: 1000, box: [450, 450, 550, 550], severity: .red),
        TipCase(name: "portrait 1080x1920", width: 1080, height: 1920, box: [417, 278, 552, 722], severity: .red),
        TipCase(name: "landscape 1920x1080", width: 1920, height: 1080, box: [400, 400, 600, 600], severity: .yellow),
        TipCase(name: "landscape box near the right", width: 1920, height: 1080, box: [300, 700, 500, 900], severity: .green),
    ])
    func arrowTipLandsOnGeometryTip(_ testCase: TipCase) async throws {
        let normalized = try Self.box(testCase.box[0], testCase.box[1], testCase.box[2], testCase.box[3])
        let size = CGSize(width: testCase.width, height: testCase.height)
        let boxRect = ArrowGeometry.outlineRect(for: normalized.pixelRect(in: size), imageSize: size)
        guard case .arrow(let arrow) = ArrowGeometry.callout(for: boxRect, imageSize: size) else {
            Issue.record("expected an arrow for \(testCase.name)")
            return
        }
        let output = try await AnnotatedImageRenderer().annotate(
            frameJPEG: Self.greyFrame(width: testCase.width, height: testCase.height),
            box: normalized, severity: testCase.severity)
        let raster = try Raster(jpeg: output)
        #expect(raster.width == testCase.width && raster.height == testCase.height)

        // Arrow pixels only: leave out the box outline band.
        let short = CGFloat(min(testCase.width, testCase.height))
        let band = short * 0.0165  // the whole stroke, dark border included
        let arrowPixels = raster.coloured(testCase.severity, in: raster.all).filter {
            !boxRect.insetBy(dx: -band, dy: -band).contains($0)
        }
        #expect(arrowPixels.count > 300, "no arrow drawn for \(testCase.name)")

        func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        let tolerance = short * 0.015
        let nearestToTip = arrowPixels.map { distance($0, arrow.tip) }.min() ?? .infinity
        #expect(nearestToTip <= tolerance, "closest arrow pixel is \(nearestToTip) px from the tip")

        // The arrow has the geometry's length: nothing past the tail, and pixels reaching it.
        let farthestFromTip = arrowPixels.map { distance($0, arrow.tip) }.max() ?? 0
        let shaft = distance(arrow.tail, arrow.tip)
        #expect(farthestFromTip <= shaft + tolerance, "arrow extends \(farthestFromTip) px, shaft is \(shaft)")
        #expect(farthestFromTip >= shaft - tolerance, "arrow reaches only \(farthestFromTip) px, shaft is \(shaft)")

        // The arrow's colour fill is at least as wide as 0.4 % of the short side, i.e. clearly visible.
        let midpoint = CGPoint(x: (arrow.tail.x + arrow.tip.x) / 2, y: (arrow.tail.y + arrow.tip.y) / 2)
        let mid = raster.coloured(testCase.severity, in: CGRect(x: midpoint.x - 1, y: midpoint.y - 1, width: 2, height: 2))
        #expect(!mid.isEmpty, "the middle of the shaft is not arrow-coloured")

        // No arrow pixel is inside the box.
        #expect(raster.coloured(testCase.severity, in: boxRect.insetBy(dx: 7, dy: 7)).isEmpty)

        // Direction: the head (a filled triangle) is at the tip, only the thin shaft at the tail,
        // so a reversed arrow would swap these counts. Both distances are symmetric, this is not.
        func count(near point: CGPoint) -> Int { arrowPixels.filter { distance($0, point) <= short * 0.05 }.count }
        let atTip = count(near: arrow.tip), atTail = count(near: arrow.tail)
        #expect(Double(atTip) > Double(atTail) * 1.5, "head side has \(atTip) px, tail side \(atTail) px")
    }

    /// The box stroke lies outside the box, so a tiny defect inside it is never covered.
    @Test func boxStrokeStaysOutsideATinyBox() async throws {
        let input = Self.greyFrame(width: 1000, height: 1000)
        // 20 x 20 px box at the centre.
        let output = try await AnnotatedImageRenderer().annotate(
            frameJPEG: input, box: try Self.box(490, 490, 510, 510), severity: .red)
        let raster = try Raster(jpeg: output)
        // The pixels just inside each edge (2 px in, 4 px in) keep the frame's grey.
        for inset in [2, 4] {
            for offset in stride(from: 490 + inset, through: 509 - inset, by: 2) {
                for (x, y) in [(offset, 490 + inset), (offset, 509 - inset), (490 + inset, offset), (509 - inset, offset)] {
                    #expect(raster.isGrey(x, y, tolerance: 20), "(\(x),\(y)) inside the box is \(raster.rgb(x, y))")
                }
            }
        }
        // ...while the outline is drawn well clear of it, around a 200 px square.
        #expect(!raster.coloured(.red, in: CGRect(x: 384, y: 495, width: 16, height: 10)).isEmpty, "outline left of the box")
        #expect(raster.coloured(.red, in: CGRect(x: 420, y: 495, width: 60, height: 10)).isEmpty, "outline crowds the box")
    }

    @Test(arguments: [0, 255], Severity.allCases)
    func arrowStaysVisibleOnBlackAndWhiteFrames(_ level: Int, _ severity: Severity) async throws {
        let output = try await AnnotatedImageRenderer().annotate(
            frameJPEG: Self.greyFrame(width: 1000, height: 1000, level: level),
            box: try Self.box(450, 450, 550, 550), severity: severity)
        let raster = try Raster(jpeg: output)
        let above = raster.coloured(severity, in: CGRect(x: 470, y: 250, width: 60, height: 140))
        #expect(above.count > 300, "\(severity) arrow on a \(level) frame: only \(above.count) px")
        // The box outline shows too.
        #expect(!raster.coloured(severity, in: CGRect(x: 380, y: 480, width: 20, height: 40)).isEmpty)
    }

    /// On a white frame the white halo vanishes, so a thin dark outline sits outside it.
    @Test func darkOutlineSeparatesArrowAndBoxFromAWhiteFrame() async throws {
        let output = try await AnnotatedImageRenderer().annotate(
            frameJPEG: Self.greyFrame(width: 1000, height: 1000, level: 255),
            box: try Self.box(450, 450, 550, 550), severity: .yellow)
        let raster = try Raster(jpeg: output)
        // Arrow: vertical shaft above the box, centred on x = 500. The dark band lies 8 to 10 px from its axis.
        #expect(raster.isDarkerThan(185, 509, 320), "no dark outline beside the shaft: \(raster.rgb(509, 320))")
        #expect(raster.isDarkerThan(185, 491, 320), "no dark outline beside the shaft: \(raster.rgb(491, 320))")
        // Box: the dark band is 14 to 16 px outside the left edge.
        #expect(raster.isDarkerThan(185, 385, 520), "no dark outline outside the box: \(raster.rgb(385, 520))")
        // Far from both, the white frame is untouched.
        #expect(!raster.isDarkerThan(240, 100, 100))
    }

    @Test func undecodableDataThrows() async {
        await #expect(throws: AnnotationError.self) {
            _ = try await AnnotatedImageRenderer().annotate(
                frameJPEG: Data([1, 2, 3]), box: try Self.box(100, 100, 200, 200), severity: .red)
        }
    }

    private static var samplePath: String? {
        let value = ProcessInfo.processInfo.environment["MECHVIEW_RENDER_SAMPLE_PATH"]
        return (value?.isEmpty == false) ? value : nil
    }

    /// Writes one rendered frame for a human to look at; runs only when the path variable is set.
    @Test(.enabled(if: Self.samplePath != nil, "set MECHVIEW_RENDER_SAMPLE_PATH to write a sample frame"))
    func writesSampleWhenRequested() async throws {
        let path = try #require(Self.samplePath)
        // Optional: MECHVIEW_RENDER_SAMPLE_LEVEL (0-255 frame brightness) and MECHVIEW_RENDER_SAMPLE_SEVERITY.
        let environment = ProcessInfo.processInfo.environment
        let level = environment["MECHVIEW_RENDER_SAMPLE_LEVEL"].flatMap { Int($0) } ?? Self.grey
        let severity = environment["MECHVIEW_RENDER_SAMPLE_SEVERITY"].flatMap { Severity(rawValue: $0) } ?? .red
        let output = try await AnnotatedImageRenderer().annotate(
            frameJPEG: Self.greyFrame(width: 1080, height: 1920, level: level),
            box: try Self.box(417, 278, 552, 722), severity: severity)
        try output.write(to: URL(fileURLWithPath: path))
    }
}
