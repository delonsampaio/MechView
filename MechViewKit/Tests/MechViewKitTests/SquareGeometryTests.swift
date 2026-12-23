import CoreGraphics
import Testing
@testable import MechViewKit

struct SquareGeometryTests {
    private let square = CGRect(x: 100, y: 100, width: 200, height: 100)

    @Test func cornersWinOverTheMiddleAndAMissIsNil() {
        func hit(_ x: CGFloat, _ y: CGFloat) -> SquareHandle? {
            SquareGeometry.handle(at: CGPoint(x: x, y: y), square: square, reach: 22)
        }
        #expect(hit(105, 105) == .topLeft)
        #expect(hit(315, 95) == .topRight)
        #expect(hit(90, 210) == .bottomLeft)
        #expect(hit(300, 200) == .bottomRight)
        #expect(hit(200, 150) == .move)
        #expect(hit(20, 20) == nil)
    }

    @Test func aTinySquareStillHasFourCorners() {
        let tiny = CGRect(x: 100, y: 100, width: 10, height: 10)
        func hit(_ x: CGFloat, _ y: CGFloat) -> SquareHandle? {
            SquareGeometry.handle(at: CGPoint(x: x, y: y), square: tiny, reach: 22)
        }
        #expect(hit(96, 96) == .topLeft)
        #expect(hit(114, 96) == .topRight)
        #expect(hit(96, 114) == .bottomLeft)
        #expect(hit(114, 114) == .bottomRight)
        #expect(hit(105, 105) == .move, "the middle still moves it")
    }

    @Test func movingStopsAtTheEdgesWithoutResizing() {
        let box = [100, 100, 300, 400]
        #expect(SquareGeometry.dragged(box, .move, dx: -500, dy: -500) == [0, 0, 200, 300])
        #expect(SquareGeometry.dragged(box, .move, dx: 900, dy: 900) == [800, 700, 1000, 1000])
        #expect(SquareGeometry.dragged(box, .move, dx: 10, dy: 20) == [120, 110, 320, 410])
    }

    @Test func resizingStopsAtTheMinimumSideAndTheEdge() {
        let box = [100, 100, 300, 400]
        #expect(SquareGeometry.dragged(box, .bottomRight, dx: -900, dy: -900) == [100, 100, 140, 140])
        #expect(SquareGeometry.dragged(box, .topLeft, dx: 900, dy: 900) == [260, 360, 300, 400])
        #expect(SquareGeometry.dragged(box, .topRight, dx: 900, dy: -900) == [0, 100, 300, 1000])
        #expect(SquareGeometry.dragged(box, .bottomLeft, dx: -900, dy: 900) == [100, 0, 1000, 400])
    }

    @Test func aDragIsMeasuredAgainstThePhotoOnScreen() {
        let moved = SquareGeometry.normalized(CGSize(width: 30, height: -40), fitted: CGSize(width: 300, height: 400))
        #expect(moved.dx == 100 && moved.dy == -100)
        let none = SquareGeometry.normalized(CGSize(width: 30, height: 30), fitted: .zero)
        #expect(none.dx == 0 && none.dy == 0)
    }

    @Test func theOnScreenSquareFollowsTheBox() {
        let rect = SquareGeometry.viewRect([250, 100, 750, 300], fitted: CGSize(width: 200, height: 400))
        #expect(rect == CGRect(x: 20, y: 100, width: 40, height: 200))
        #expect(NormalizedBox(array: SquareGeometry.newSquare) != nil)
    }
}
