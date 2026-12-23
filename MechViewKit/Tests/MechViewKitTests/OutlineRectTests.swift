import CoreGraphics
import Testing
@testable import MechViewKit

struct OutlineRectTests {
    private let image = CGSize(width: 900, height: 1600)

    @Test func aSmallBoxGetsRoomAroundTheDefect() {
        let box = CGRect(x: 408, y: 699, width: 112, height: 74)
        let outline = ArrowGeometry.outlineRect(for: box, imageSize: image)
        #expect(outline.width == 180 && outline.height == 180)  // 20% of the short side
        #expect(outline.midX == box.midX && outline.midY == box.midY)
    }

    @Test func aLargeBoxGetsOnlyASmallMargin() {
        let box = CGRect(x: 200, y: 400, width: 400, height: 300)
        #expect(ArrowGeometry.outlineRect(for: box, imageSize: image) == box.insetBy(dx: -18, dy: -18))
    }

    @Test func aCornerBoxStaysVisibleInsideThePhotoAndStillHoldsTheDefect() {
        let box = CGRect(x: 850, y: 30, width: 40, height: 40)
        let outline = ArrowGeometry.outlineRect(for: box, imageSize: image)
        #expect(outline.minY == 18 && outline.width == 188)
        #expect(outline.maxX == 890)  // never inside the defect box
        #expect(outline.contains(box))
    }

    @Test func aBoxCoveringTheWholePhotoIsNotShrunk() {
        let box = CGRect(origin: .zero, size: image)
        #expect(ArrowGeometry.outlineRect(for: box, imageSize: image) == box)
    }
}
