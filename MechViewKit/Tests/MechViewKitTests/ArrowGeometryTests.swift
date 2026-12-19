import CoreGraphics
import Testing
@testable import MechViewKit

@Suite("ArrowGeometry")
struct ArrowGeometryTests {
    private let square = CGSize(width: 1000, height: 1000)
    private let nan = CGFloat.nan
    private let inf = CGFloat.infinity

    /// Asserts the SPEC §9 invariants shared by every arrow and returns the arrow.
    ///
    /// All range checks are closed (`CGRect.contains` excludes the max edges, but a clamped
    /// point may sit exactly on them) and the shaft is tested against the closed box.
    @discardableResult
    private func expectArrow(
        _ callout: Callout, box: CGRect, imageSize: CGSize,
        sourceLocation: SourceLocation = #_sourceLocation
    ) -> Arrow? {
        guard case .arrow(let arrow) = callout else {
            Issue.record("expected an arrow, got \(callout)", sourceLocation: sourceLocation)
            return nil
        }
        let short = min(imageSize.width, imageSize.height)
        let inset = short * 0.02
        let minTail = short * 0.06
        let eps = 1e-9
        #expect(
            !(box.minX - eps...box.maxX + eps).contains(arrow.tip.x) || !(box.minY - eps...box.maxY + eps).contains(arrow.tip.y),
            "tip must be strictly outside the box", sourceLocation: sourceLocation
        )
        #expect(
            (1 - eps...imageSize.width - 1 + eps).contains(arrow.tip.x)
                && (1 - eps...imageSize.height - 1 + eps).contains(arrow.tip.y),
            "tip must be at least 1 px inside the image", sourceLocation: sourceLocation
        )
        #expect(
            (inset - eps...imageSize.width - inset + eps).contains(arrow.tail.x)
                && (inset - eps...imageSize.height - inset + eps).contains(arrow.tail.y),
            "tail must be inside the image inset", sourceLocation: sourceLocation
        )
        #expect(
            hypot(arrow.tail.x - arrow.tip.x, arrow.tail.y - arrow.tip.y) >= minTail - eps,
            "tail must be at least the minimum length from the tip", sourceLocation: sourceLocation
        )
        #expect(!segmentIntersects(arrow, box), "shaft \(arrow) crosses box \(box)", sourceLocation: sourceLocation)
        return arrow
    }

    /// Distance from `point` to the nearest of the four box edge midpoints.
    private func distanceToNearestEdgeMidpoint(_ point: CGPoint, _ box: CGRect) -> Double {
        [CGPoint(x: box.midX, y: box.minY), CGPoint(x: box.midX, y: box.maxY),
         CGPoint(x: box.minX, y: box.midY), CGPoint(x: box.maxX, y: box.midY)]
            .map { hypot(point.x - $0.x, point.y - $0.y) }
            .min()!
    }

    @Test func centeredSmallBoxPointsFromTopOnTie() {
        let box = CGRect(x: 450, y: 450, width: 100, height: 100)
        let callout = ArrowGeometry.callout(for: box, imageSize: square)
        guard let arrow = expectArrow(callout, box: box, imageSize: square) else { return }
        #expect(arrow.tail.y < arrow.tip.y)
        #expect(arrow.tip.x == 500)
        #expect(abs(arrow.tip.y - (450 - 15)) < 1e-9)          // 1.5 % gap above the top edge
        #expect(abs(arrow.tail.y - (450 - 15 - 120)) < 1e-9)   // 12 % tail
    }

    @Test func boxNearTopEdgeUsesBottomSide() {
        let box = CGRect(x: 450, y: 10, width: 100, height: 100)
        let callout = ArrowGeometry.callout(for: box, imageSize: square)
        guard let arrow = expectArrow(callout, box: box, imageSize: square) else { return }
        #expect(arrow.tail.y > arrow.tip.y)
        #expect(arrow.tip.y > box.maxY)
    }

    @Test func leftBeatsRightOnTie() {
        // Free space: top 5, left 400, right 400, bottom 95 -> left and right tie; left wins.
        let box = CGRect(x: 400, y: 5, width: 200, height: 900)
        let callout = ArrowGeometry.callout(for: box, imageSize: square)
        guard let arrow = expectArrow(callout, box: box, imageSize: square) else { return }
        #expect(arrow.tip.x < box.minX)       // tip is left of the box
        #expect(arrow.tail.x < arrow.tip.x)   // tail is further left
    }

    @Test func cornerBoxAimsFromTheRight() {
        // Free space: top 0, left 0, right 980, bottom 980 -> right and bottom tie; right wins.
        let box = CGRect(x: 0, y: 0, width: 20, height: 20)
        let callout = ArrowGeometry.callout(for: box, imageSize: square)
        guard let arrow = expectArrow(callout, box: box, imageSize: square) else { return }
        // The tip stays at the middle of the right edge (+ 1.5 % gap) even though that is above the inset.
        #expect(arrow.tip == CGPoint(x: 35, y: 10))
        // Only the tail is clamped into the inset, so the shaft tilts.
        #expect(arrow.tail == CGPoint(x: 155, y: 20))
    }

    @Test func tinyCornerBoxesAreAimedAt() {
        for box in [CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 0, y: 0, width: 5, height: 5)] {
            let callout = ArrowGeometry.callout(for: box, imageSize: square)
            guard let arrow = expectArrow(callout, box: box, imageSize: square) else { continue }
            #expect(distanceToNearestEdgeMidpoint(arrow.tip, box) <= 15 + 1, "tip is not aimed at \(box)")
            #expect(arrow.tip == CGPoint(x: box.maxX + 15, y: box.midY))
        }
    }

    @Test(arguments: [
        CGSize(width: 1000, height: 1000), CGSize(width: 800, height: 1600), CGSize(width: 1600, height: 800),
    ])
    func boxTouchingEachImageEdgeIsAimedAt(size: CGSize) {
        let gap = min(size.width, size.height) * 0.015
        let boxes = [
            ("top", CGRect(x: size.width * 0.4, y: 0, width: size.width * 0.2, height: size.height * 0.1)),
            ("bottom", CGRect(x: size.width * 0.4, y: size.height * 0.9, width: size.width * 0.2, height: size.height * 0.1)),
            ("left", CGRect(x: 0, y: size.height * 0.4, width: size.width * 0.1, height: size.height * 0.2)),
            ("right", CGRect(x: size.width * 0.9, y: size.height * 0.4, width: size.width * 0.1, height: size.height * 0.2)),
            ("top-left corner", CGRect(x: 0, y: 0, width: 10, height: 10)),
            ("bottom-right corner", CGRect(x: size.width - 5, y: size.height - 5, width: 5, height: 5)),
        ]
        for (name, box) in boxes {
            let callout = ArrowGeometry.callout(for: box, imageSize: size)
            guard let arrow = expectArrow(callout, box: box, imageSize: size) else { continue }
            #expect(
                distanceToNearestEdgeMidpoint(arrow.tip, box) <= gap + 1,
                "\(name) box on \(size): tip \(arrow.tip) is not aimed at the box"
            )
        }
    }

    @Test(arguments: [CGSize(width: 800, height: 1600), CGSize(width: 1600, height: 800)])
    func centeredBoxInPortraitAndLandscape(size: CGSize) {
        let box = CGRect(x: size.width * 0.45, y: size.height * 0.45, width: size.width * 0.1, height: size.height * 0.1)
        let callout = ArrowGeometry.callout(for: box, imageSize: size)
        guard let arrow = expectArrow(callout, box: box, imageSize: size) else { return }
        #expect(distanceToNearestEdgeMidpoint(arrow.tip, box) <= min(size.width, size.height) * 0.015 + 1)
    }

    @Test func hugeBoxIsOutlineOnly() {
        let box = NormalizedBox(array: [25, 25, 975, 975])!.pixelRect(in: square)   // covers 90 % per side, 95 % of the frame
        #expect(ArrowGeometry.callout(for: box, imageSize: square) == .outlineOnly)
        let wide = CGRect(x: 10, y: 10, width: 980, height: 980)
        #expect(ArrowGeometry.callout(for: wide, imageSize: square) == .outlineOnly)
    }

    @Test func tallBoxInLandscapeImage() {
        let size = CGSize(width: 1920, height: 1080)
        let box = CGRect(x: 300, y: 40, width: 200, height: 1000)
        let callout = ArrowGeometry.callout(for: box, imageSize: size)
        guard let arrow = expectArrow(callout, box: box, imageSize: size) else { return }
        #expect(arrow.tip.x > box.maxX)    // approaches from the right, where there is more room
        #expect(arrow.tail.x > arrow.tip.x)
    }

    @Test func neverCoversDefect() {
        var rng = SplitMix64(seed: 0x4D656368_56696577)
        let sizes = [
            CGSize(width: 1000, height: 1000), CGSize(width: 1920, height: 1080),
            CGSize(width: 1080, height: 1920), CGSize(width: 1280, height: 720),
        ]
        var arrows = 0
        var outlines = 0
        for i in 0..<200 {
            let size = sizes[i % sizes.count]
            // Every fourth box is near full-frame so the outline-only branch is exercised too.
            let nearFull = i % 4 == 3
            let ymin = nearFull ? rng.next(in: 0...60) : rng.next(in: 0...990)
            let xmin = nearFull ? rng.next(in: 0...60) : rng.next(in: 0...990)
            let ymax = nearFull ? rng.next(in: 940...1000) : rng.next(in: (ymin + 1)...1000)
            let xmax = nearFull ? rng.next(in: 940...1000) : rng.next(in: (xmin + 1)...1000)
            let normalized = NormalizedBox(array: [ymin, xmin, ymax, xmax])!
            let box = normalized.pixelRect(in: size)
            switch ArrowGeometry.callout(for: box, imageSize: size) {
            case .outlineOnly:
                outlines += 1
            case .arrow(let arrow):
                arrows += 1
                expectArrow(.arrow(arrow), box: box, imageSize: size)
                #expect(
                    distanceToNearestEdgeMidpoint(arrow.tip, box) <= min(size.width, size.height) * 0.015 + 1,
                    "arrow \(arrow) is not aimed at box \(box)"
                )
            }
        }
        // Guard against a vacuous test: the generator must exercise both outcomes.
        #expect(arrows > 20)
        #expect(outlines > 0)
    }

    @Test func zeroSizedImageIsOutlineOnly() {
        #expect(ArrowGeometry.callout(for: .zero, imageSize: .zero) == .outlineOnly)
    }

    @Test func nonFiniteOrNonPositiveImageSizeIsOutlineOnly() {
        let box = CGRect(x: 450, y: 450, width: 100, height: 100)
        let sizes = [
            CGSize(width: nan, height: 1000), CGSize(width: 1000, height: nan),
            CGSize(width: inf, height: 1000), CGSize(width: 1000, height: inf),
            CGSize(width: inf, height: inf), CGSize(width: -inf, height: 1000),
            CGSize(width: -100, height: 1000), CGSize(width: 1000, height: 0),
        ]
        for size in sizes {
            #expect(ArrowGeometry.callout(for: box, imageSize: size) == .outlineOnly, "size \(size)")
        }
    }

    /// At these sizes no side has room for a tail of the minimum length, so each one is outline-only
    /// (and nothing traps on the tiny arithmetic).
    @Test func tinyImagesDoNotTrap() {
        for size in [CGSize(width: 1, height: 1), CGSize(width: 2, height: 2), CGSize(width: 0.5, height: 100)] {
            let box = CGRect(x: 0, y: 0, width: size.width / 2, height: size.height / 2)
            #expect(ArrowGeometry.callout(for: box, imageSize: size) == .outlineOnly, "size \(size)")
        }
    }

    @Test func nonFiniteBoxEdgesAreOutlineOnly() {
        let boxes = [
            CGRect(x: nan, y: 450, width: 100, height: 100),
            CGRect(x: 450, y: nan, width: 100, height: 100),
            CGRect(x: 450, y: 450, width: nan, height: 100),
            CGRect(x: 450, y: 450, width: 100, height: nan),
            CGRect(x: inf, y: 450, width: 100, height: 100),
            CGRect(x: 450, y: 450, width: inf, height: 100),
            CGRect(x: 450, y: -inf, width: 100, height: 100),
            CGRect.infinite, CGRect.null,
        ]
        for box in boxes {
            #expect(ArrowGeometry.callout(for: box, imageSize: square) == .outlineOnly, "box \(box)")
        }
    }

    // MARK: helpers

    /// Slab test: does the closed segment tail-tip touch the closed rect?
    private func segmentIntersects(_ arrow: Arrow, _ rect: CGRect) -> Bool {
        var t0 = 0.0, t1 = 1.0
        let d = (x: arrow.tip.x - arrow.tail.x, y: arrow.tip.y - arrow.tail.y)
        let axes: [(p: Double, d: Double, lo: Double, hi: Double)] = [
            (arrow.tail.x, d.x, rect.minX, rect.maxX),
            (arrow.tail.y, d.y, rect.minY, rect.maxY),
        ]
        for a in axes {
            if a.d == 0 {
                if a.p < a.lo || a.p > a.hi { return false }
            } else {
                var ta = (a.lo - a.p) / a.d, tb = (a.hi - a.p) / a.d
                if ta > tb { swap(&ta, &tb) }
                t0 = max(t0, ta)
                t1 = min(t1, tb)
                if t0 > t1 { return false }
            }
        }
        return true
    }
}

/// Deterministic generator so the property test is reproducible.
private struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func next(in range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }
}
