import Foundation

/// A normalized point in Gemini's 0...1000 space, stored as `[y, x]` (y before x, like `box_2d`).
public struct NormalizedPoint: Sendable, Equatable {
    public var y: Int
    public var x: Int

    public init(y: Int, x: Int) {
        self.y = y
        self.x = x
    }
}

extension NormalizedPoint: Codable {
    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        y = try container.decode(Int.self)
        x = try container.decode(Int.self)
        guard container.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected exactly two values [y, x].")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(y)
        try container.encode(x)
    }
}

/// An editable callout for one finding's frame. The baked `annotated/<id>.jpg` is derived from the raw
/// frame plus this data. Defined and round-trip tested only: not wired in M1 (no storage, no renderer change).
public struct Annotation: Codable, Sendable, Equatable {
    public var findingID: String
    /// `[ymin, xmin, ymax, xmax]`, integers 0...1000.
    public var box2d: [Int]
    public var arrowTail: NormalizedPoint?
    public var arrowTip: NormalizedPoint?
    public var label: String?
    public var isUserEdited: Bool

    public init(
        findingID: String,
        box2d: [Int],
        arrowTail: NormalizedPoint? = nil,
        arrowTip: NormalizedPoint? = nil,
        label: String? = nil,
        isUserEdited: Bool = false
    ) {
        self.findingID = findingID
        self.box2d = box2d
        self.arrowTail = arrowTail
        self.arrowTip = arrowTip
        self.label = label
        self.isUserEdited = isUserEdited
    }

    private enum CodingKeys: String, CodingKey {
        case findingID, box2d = "box_2d", arrowTail, arrowTip, label, isUserEdited
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        findingID = try c.decode(String.self, forKey: .findingID)
        box2d = try c.decode([Int].self, forKey: .box2d)
        arrowTail = try c.decodeIfPresent(NormalizedPoint.self, forKey: .arrowTail)
        arrowTip = try c.decodeIfPresent(NormalizedPoint.self, forKey: .arrowTip)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        isUserEdited = try c.decodeIfPresent(Bool.self, forKey: .isUserEdited) ?? false
    }
}
