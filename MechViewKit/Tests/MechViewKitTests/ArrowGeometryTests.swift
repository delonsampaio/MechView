import CoreGraphics
import Testing
@testable import MechViewKit

@Suite("ArrowGeometry")
struct ArrowGeometryTests {
    private let square = CGSize(width: 1000, height: 1000)

    /// Asserts the SPEC §9 invariants shared by every arrow and returns the arrow.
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
        // Closed ranges: CGRect.contains excludes the max edges, but a clamped point may sit exactly on them.
        func insideInset(_ p: CGPoint) -> Bool {
            (inset - 1e-9...imageSize.width - inset + 1e-9).contains(p.x)
                && (inset - 1e-9...imageSize.height - inset + 1e-9).contains(p.y)
        }
        #expect(!box.contains(arrow.tip), "tip must be outside the box", sourceLocation: sourceLocation)
        #expect(insideInset(arrow.tip), "tip must be inside the image inset", sourceLocation: sourceLocation)
        #expect(insideInset(arrow.tail), "tail must be inside the image inset", sourceLocation: sourceLocation)
        #expect(
            hypot(arrow.tail.x - arrow.tip.x, arrow.tail.y - arrow.tip.y) >= minTail - 1e-9,
            "tail must be at least the minimum length from the tip", sourceLocation: sourceLocation
        )
        return arrow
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

    @Test func cornerBoxStaysInside() {
        let box = CGRect(x: 0, y: 0, width: 20, height: 20)
        let callout = ArrowGeometry.callout(for: box, imageSize: square)
        expectArrow(callout, box: box, imageSize: square)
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
        #expect(!segmentIntersects(arrow, box))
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
                #expect(!segmentIntersects(arrow, box), "arrow \(arrow) crosses box \(box)")
            }
        }
        // Guard against a vacuous test: the generator must exercise both outcomes.
        #expect(arrows > 20)
        #expect(outlines > 0)
    }

    @Test func zeroSizedImageIsOutlineOnly() {
        #expect(ArrowGeometry.callout(for: .zero, imageSize: .zero) == .outlineOnly)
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
