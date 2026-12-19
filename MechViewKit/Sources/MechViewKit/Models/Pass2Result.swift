import Foundation

/// The Pass 2 reply for one finding's frame (SPEC §7.2).
///
/// Model output is never trusted: a `box_2d` that is not an array of integers decodes
/// to `nil` instead of throwing, so one malformed reply cannot fail the whole run.
public struct Pass2Result: Codable, Sendable, Equatable {
    public var found: Bool
    public var box2d: [Int]?
    public var label: String?

    public init(found: Bool, box2d: [Int]? = nil, label: String? = nil) {
        self.found = found
        self.box2d = box2d
        self.label = label
    }

    /// The box only if it passes `NormalizedBox` validation; otherwise treat as not found.
    public var validBox: NormalizedBox? {
        box2d.flatMap(NormalizedBox.init(array:))
    }

    private enum CodingKeys: String, CodingKey {
        case found
        case box2d = "box_2d"
        case label
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        found = try container.decode(Bool.self, forKey: .found)
        box2d = try? container.decodeIfPresent([Int].self, forKey: .box2d)
        label = try? container.decodeIfPresent(String.self, forKey: .label)
    }
}
