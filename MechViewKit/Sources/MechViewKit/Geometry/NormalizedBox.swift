import CoreGraphics

/// A bounding box in Gemini's normalized 0...1000 space (SPEC §9).
///
/// Gemini returns `box_2d` as `[ymin, xmin, ymax, xmax]`, y before x.
/// Pixel coordinates use a top-left origin.
public struct NormalizedBox: Sendable, Equatable {
    public static let range = 0...1000

    public let ymin: Int
    public let xmin: Int
    public let ymax: Int
    public let xmax: Int

    /// Fails unless `array` is four integers in `0...1000` with `ymin < ymax` and `xmin < xmax`.
    public init?(array: [Int]) {
        guard array.count == 4, array.allSatisfy(Self.range.contains) else { return nil }
        let (ymin, xmin, ymax, xmax) = (array[0], array[1], array[2], array[3])
        guard ymin < ymax, xmin < xmax else { return nil }
        self.ymin = ymin
        self.xmin = xmin
        self.ymax = ymax
        self.xmax = xmax
    }

    /// `[ymin, xmin, ymax, xmax]`, the inverse of `init(array:)`.
    public var array: [Int] { [ymin, xmin, ymax, xmax] }

    /// The box in pixels of an image of the given size.
    public func pixelRect(in size: CGSize) -> CGRect {
        let scaleX = size.width / 1000
        let scaleY = size.height / 1000
        return CGRect(
            x: CGFloat(xmin) * scaleX,
            y: CGFloat(ymin) * scaleY,
            width: CGFloat(xmax - xmin) * scaleX,
            height: CGFloat(ymax - ymin) * scaleY
        )
    }
}
