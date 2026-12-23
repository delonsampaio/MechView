import CoreGraphics
import Foundation
import ImageIO
import MechViewKit
import UIKit

enum AnnotationError: Error, Equatable {
    case undecodableImage
    case encodingFailed
}

/// Bakes the callout (box outline plus severity-coloured arrow) onto a JPEG frame (SPEC section 9).
/// Holds no state, so it is `Sendable`; every UIKit object is created inside the call.
struct AnnotatedImageRenderer: Annotating {
    static let jpegQuality: CGFloat = 0.9

    /// Solid sRGB severity colours, clearly distinguishable from each other and from road/engine greys.
    static func rgb(for severity: Severity) -> (r: UInt8, g: UInt8, b: UInt8) {
        switch severity {
        case .red: (0xE5, 0x39, 0x35)
        case .yellow: (0xF9, 0xA8, 0x25)
        case .green: (0x2E, 0x7D, 0x32)
        }
    }

    /// Sizes as fractions of the image's short side.
    private enum Scale {
        static let shaftWidth: CGFloat = 0.008
        static let headLength: CGFloat = 0.045
        static let headWidth: CGFloat = 0.035
        static let boxLineWidth: CGFloat = 0.004
        /// White border added on each side of the arrow and of the box outline.
        static let outlineWidth: CGFloat = 0.004
        /// Thin dark border outside the white one, so the callout also reads on white and very
        /// bright frames (where the white halo and the yellow alone have almost no contrast).
        static let darkOutlineWidth: CGFloat = 0.002
        static let darkOutlineAlpha: CGFloat = 0.6
    }

    func annotate(frameJPEG: Data, box: NormalizedBox?, severity: Severity) async throws -> Data {
        try await annotate(frameJPEG: frameJPEG, box: box, severity: severity, exact: false)
    }

    @concurrent
    func annotate(frameJPEG: Data, box: NormalizedBox?, severity: Severity, exact: Bool) async throws -> Data {
        guard let box else { return frameJPEG }
        guard let source = CGImageSourceCreateWithData(frameJPEG as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw AnnotationError.undecodableImage
        }
        // Pixel size of the decoded bitmap. Drawing the CGImage (not a UIImage with orientation)
        // keeps pixel coordinates identical to the frame; frames are already upright.
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        let pixels = box.pixelRect(in: size)
        let boxRect = exact ? pixels : ArrowGeometry.outlineRect(for: pixels, imageSize: size)
        let callout = ArrowGeometry.callout(for: boxRect, imageSize: size)
        let short = min(size.width, size.height)
        let colour = Self.uiColor(for: severity)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1  // output pixels equal input pixels on any device
        format.opaque = true
        format.preferredRange = .standard  // plain sRGB, so the colours stay as specified
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let data = renderer.jpegData(withCompressionQuality: Self.jpegQuality) { context in
            UIImage(cgImage: cgImage).draw(in: CGRect(origin: .zero, size: size))
            let cg = context.cgContext
            cg.setLineJoin(.round)

            // Box outline: dark border, white halo, severity colour on top. A stroke is centred on
            // its path, so the path is the box pushed outward by half the full stroke width: the
            // whole outline then lies outside the box and never covers a small defect inside it.
            let colourWidth = short * Scale.boxLineWidth
            let haloWidth = colourWidth + 2 * short * Scale.outlineWidth
            let darkWidth = haloWidth + 2 * short * Scale.darkOutlineWidth
            let outline = boxRect.insetBy(dx: -darkWidth / 2, dy: -darkWidth / 2)
            cg.setStrokeColor(Self.darkOutline.cgColor)
            cg.setLineWidth(darkWidth)
            cg.stroke(outline)
            cg.setStrokeColor(UIColor.white.cgColor)
            cg.setLineWidth(haloWidth)
            cg.stroke(outline)
            cg.setStrokeColor(colour.cgColor)
            cg.setLineWidth(colourWidth)
            cg.stroke(outline)

            guard case .arrow(let arrow) = callout else { return }
            Self.drawArrow(arrow, in: cg, short: short, colour: colour)
        }
        guard !data.isEmpty else { throw AnnotationError.encodingFailed }
        return data
    }

    private static let darkOutline = UIColor(white: 0, alpha: Scale.darkOutlineAlpha)

    private static func uiColor(for severity: Severity) -> UIColor {
        let c = rgb(for: severity)
        return UIColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
    }

    /// Shaft from tail to the head's base, filled triangular head with its apex at the tip.
    /// A white stroke, then a thin dark one, is laid under both so the arrow reads on any background.
    private static func drawArrow(_ arrow: Arrow, in cg: CGContext, short: CGFloat, colour: UIColor) {
        let dx = arrow.tip.x - arrow.tail.x
        let dy = arrow.tip.y - arrow.tail.y
        let length = hypot(dx, dy)
        guard length > 0 else { return }
        let ux = dx / length, uy = dy / length  // unit vector tail -> tip
        let headLength = min(short * Scale.headLength, length)
        let halfHead = short * Scale.headWidth / 2
        let base = CGPoint(x: arrow.tip.x - ux * headLength, y: arrow.tip.y - uy * headLength)
        // Perpendicular to the shaft.
        let head = CGMutablePath()
        head.move(to: arrow.tip)
        head.addLine(to: CGPoint(x: base.x - uy * halfHead, y: base.y + ux * halfHead))
        head.addLine(to: CGPoint(x: base.x + uy * halfHead, y: base.y - ux * halfHead))
        head.closeSubpath()

        let shaftWidth = short * Scale.shaftWidth
        let border = short * Scale.outlineWidth
        let darkBorder = short * Scale.darkOutlineWidth

        // Dark outline underneath, then the white one.
        for (outline, extra) in [(darkOutline, border + darkBorder), (UIColor.white, border)] {
            cg.setStrokeColor(outline.cgColor)
            cg.setFillColor(outline.cgColor)
            cg.setLineCap(.round)
            cg.setLineWidth(shaftWidth + 2 * extra)
            cg.move(to: arrow.tail)
            cg.addLine(to: base)
            cg.strokePath()
            cg.setLineWidth(2 * extra)
            cg.addPath(head)
            cg.drawPath(using: .fillStroke)
        }

        // Severity colour on top.
        cg.setStrokeColor(colour.cgColor)
        cg.setFillColor(colour.cgColor)
        cg.setLineCap(.butt)
        cg.setLineWidth(shaftWidth)
        cg.move(to: arrow.tail)
        cg.addLine(to: base)
        cg.strokePath()
        cg.addPath(head)
        cg.fillPath()
    }
}
