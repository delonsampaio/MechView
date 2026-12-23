import CoreGraphics

/// What a finger grabbed in the square adjuster.
public enum SquareHandle: Sendable, Equatable {
    case move, topLeft, topRight, bottomLeft, bottomRight
}

/// The maths of dragging a finding's square. Boxes are `[ymin, xmin, ymax, xmax]` in 0...1000.
public enum SquareGeometry {
    /// The smallest side a square can be dragged to, so it stays visible and grabbable.
    public static let minimumSide = 40
    /// The square offered when a finding has none: the middle quarter of the photo.
    public static let newSquare = [375, 375, 625, 625]

    /// The middle of the square moves it, so a tiny one can still be moved; else the nearest corner
    /// within `reach` points, else the body, else nothing.
    public static func handle(at point: CGPoint, square: CGRect, reach: CGFloat) -> SquareHandle? {
        if square.insetBy(dx: square.width / 4, dy: square.height / 4).contains(point) { return .move }
        let corners: [(SquareHandle, CGPoint)] = [
            (.topLeft, CGPoint(x: square.minX, y: square.minY)),
            (.topRight, CGPoint(x: square.maxX, y: square.minY)),
            (.bottomLeft, CGPoint(x: square.minX, y: square.maxY)),
            (.bottomRight, CGPoint(x: square.maxX, y: square.maxY)),
        ]
        let nearest = corners
            .map { ($0.0, hypot(point.x - $0.1.x, point.y - $0.1.y)) }
            .min { $0.1 < $1.1 }
        if let nearest, nearest.1 <= reach { return nearest.0 }
        return square.contains(point) ? .move : nil
    }

    /// The box after dragging `handle` by `dx`, `dy` thousandths, kept inside the photo.
    public static func dragged(_ box: [Int], _ handle: SquareHandle, dx: Int, dy: Int) -> [Int] {
        guard box.count == 4 else { return box }
        var (top, left, bottom, right) = (box[0], box[1], box[2], box[3])
        func clamp(_ value: Int, _ low: Int, _ high: Int) -> Int { min(max(value, low), max(low, high)) }
        if handle == .move {
            let x = clamp(dx, -left, 1000 - right)
            let y = clamp(dy, -top, 1000 - bottom)
            return [top + y, left + x, bottom + y, right + x]
        }
        if handle == .topLeft || handle == .topRight {
            top = clamp(top + dy, 0, bottom - minimumSide)
        } else {
            bottom = clamp(bottom + dy, top + minimumSide, 1000)
        }
        if handle == .topLeft || handle == .bottomLeft {
            left = clamp(left + dx, 0, right - minimumSide)
        } else {
            right = clamp(right + dx, left + minimumSide, 1000)
        }
        return [top, left, bottom, right]
    }

    /// A drag in points, as thousandths of the photo as shown.
    public static func normalized(_ translation: CGSize, fitted: CGSize) -> (dx: Int, dy: Int) {
        guard fitted.width > 0, fitted.height > 0 else { return (0, 0) }
        return (
            Int((translation.width / fitted.width * 1000).rounded()),
            Int((translation.height / fitted.height * 1000).rounded()))
    }

    /// The box in points of the photo as shown.
    public static func viewRect(_ box: [Int], fitted: CGSize) -> CGRect {
        NormalizedBox(array: box)?.pixelRect(in: fitted) ?? .zero
    }
}
