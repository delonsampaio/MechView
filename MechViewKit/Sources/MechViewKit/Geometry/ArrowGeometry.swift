import CoreGraphics

/// A callout arrow: the shaft runs from `tail` to `tip`; the head is drawn at `tip`.
public struct Arrow: Sendable, Equatable {
    public var tail: CGPoint
    public var tip: CGPoint

    public init(tail: CGPoint, tip: CGPoint) {
        self.tail = tail
        self.tip = tip
    }
}

/// How a finding is marked on its frame.
public enum Callout: Sendable, Equatable {
    case arrow(Arrow)
    /// No side has room for an arrow that would not cover the defect; draw only the box outline.
    case outlineOnly
}

/// Pure arrow placement (SPEC §9). Top-left origin; all values are in image pixels.
public enum ArrowGeometry {
    /// Distances as fractions of the short image side.
    private static let gapFraction: CGFloat = 0.015
    private static let insetFraction: CGFloat = 0.02
    private static let tailFraction: CGFloat = 0.12
    private static let minTailFraction: CGFloat = 0.06
    private static let marginFraction: CGFloat = 0.02
    private static let minOutlineFraction: CGFloat = 0.2

    /// Candidate sides in tie-break order.
    private enum Side: CaseIterable {
        case top, left, right, bottom

        /// Unit vector pointing away from the box.
        var outward: CGVector {
            switch self {
            case .top: CGVector(dx: 0, dy: -1)
            case .left: CGVector(dx: -1, dy: 0)
            case .right: CGVector(dx: 1, dy: 0)
            case .bottom: CGVector(dx: 0, dy: 1)
            }
        }

        func edgeMidpoint(of box: CGRect) -> CGPoint {
            switch self {
            case .top: CGPoint(x: box.midX, y: box.minY)
            case .left: CGPoint(x: box.minX, y: box.midY)
            case .right: CGPoint(x: box.maxX, y: box.midY)
            case .bottom: CGPoint(x: box.midX, y: box.maxY)
            }
        }

        func freeSpace(around box: CGRect, in image: CGSize) -> CGFloat {
            switch self {
            case .top: box.minY
            case .left: box.minX
            case .right: image.width - box.maxX
            case .bottom: image.height - box.maxY
            }
        }
    }

    /// The rectangle to draw around a defect `box`: a small margin on every side and at least 20 %
    /// of the short image side each way, so the outline does not crowd a small defect. It is kept
    /// inside the photo where possible and always contains the whole `box`.
    public static func outlineRect(for box: CGRect, imageSize: CGSize) -> CGRect {
        let short = min(imageSize.width, imageSize.height)
        let margin = short * marginFraction
        let minSide = short * minOutlineFraction
        func span(_ mid: CGFloat, _ side: CGFloat, limit: CGFloat) -> (start: CGFloat, length: CGFloat) {
            let length = min(max(side + 2 * margin, minSide), limit - 2 * margin)
            return (min(max(mid - length / 2, margin), limit - margin - length), length)
        }
        let x = span(box.midX, box.width, limit: imageSize.width)
        let y = span(box.midY, box.height, limit: imageSize.height)
        return CGRect(x: x.start, y: y.start, width: x.length, height: y.length).union(box)
    }

    /// The callout for a defect `box` (pixels) on an image of `imageSize`.
    ///
    /// Sides are ranked by free space beyond the box edge (ties: top, left, right, bottom).
    /// For each side in turn the tip sits at the middle of the box edge, offset outward by the
    /// gap; it is never moved sideways, so the arrow always points at the box. Only the tail is
    /// clamped into the image inset, which may tilt the shaft. A side fails when the tip would
    /// be less than 1 px inside the image, the tail is shorter than the minimum, or the shaft
    /// would touch the box; if every side fails, or any input is not finite, only the outline
    /// is drawn.
    public static func callout(for box: CGRect, imageSize: CGSize) -> Callout {
        guard imageSize.width.isFinite, imageSize.height.isFinite,
              imageSize.width > 0, imageSize.height > 0,
              box.minX.isFinite, box.minY.isFinite, box.maxX.isFinite, box.maxY.isFinite
        else { return .outlineOnly }
        let short = min(imageSize.width, imageSize.height)
        let gap = short * gapFraction
        let inset = short * insetFraction
        let tailLength = short * tailFraction
        let minTail = short * minTailFraction

        let safeX = inset...(imageSize.width - inset)
        let safeY = inset...(imageSize.height - inset)
        func clamped(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x, safeX.lowerBound), safeX.upperBound),
                    y: min(max(p.y, safeY.lowerBound), safeY.upperBound))
        }

        let ranked = Side.allCases.enumerated()
            .map { (order: $0.offset, side: $0.element, free: $0.element.freeSpace(around: box, in: imageSize)) }
            .sorted { $0.free != $1.free ? $0.free > $1.free : $0.order < $1.order }

        for (_, side, _) in ranked {
            let d = side.outward
            let edge = side.edgeMidpoint(of: box)
            let tip = CGPoint(x: edge.x + d.dx * gap, y: edge.y + d.dy * gap)
            guard tip.x >= 1, tip.x <= imageSize.width - 1,
                  tip.y >= 1, tip.y <= imageSize.height - 1 else { continue }
            let tail = clamped(CGPoint(x: tip.x + d.dx * tailLength, y: tip.y + d.dy * tailLength))
            guard hypot(tail.x - tip.x, tail.y - tip.y) >= minTail else { continue }
            guard !segmentTouches(box, from: tail, to: tip) else { continue }
            return .arrow(Arrow(tail: tail, tip: tip))
        }
        return .outlineOnly
    }

    /// Does the closed segment `a`-`b` touch the closed `rect`? (Slab test.)
    private static func segmentTouches(_ rect: CGRect, from a: CGPoint, to b: CGPoint) -> Bool {
        var t0: CGFloat = 0, t1: CGFloat = 1
        let axes: [(p: CGFloat, d: CGFloat, lo: CGFloat, hi: CGFloat)] = [
            (a.x, b.x - a.x, rect.minX, rect.maxX),
            (a.y, b.y - a.y, rect.minY, rect.maxY),
        ]
        for axis in axes {
            if axis.d == 0 {
                if axis.p < axis.lo || axis.p > axis.hi { return false }
            } else {
                var ta = (axis.lo - axis.p) / axis.d, tb = (axis.hi - axis.p) / axis.d
                if ta > tb { swap(&ta, &tb) }
                t0 = max(t0, ta)
                t1 = min(t1, tb)
                if t0 > t1 { return false }
            }
        }
        return true
    }
}
