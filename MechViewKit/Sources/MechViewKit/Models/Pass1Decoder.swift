import Foundation

/// A finding that failed to decode and was skipped, with its position in the model's array.
public struct DroppedFinding: Sendable, Equatable, Codable {
    public var index: Int
    public var reason: String

    public init(index: Int, reason: String) {
        self.index = index
        self.reason = reason
    }
}

public struct Pass1Decoding: Sendable, Equatable, Codable {
    public var findings: [Finding]
    public var dropped: [DroppedFinding]

    public init(findings: [Finding], dropped: [DroppedFinding]) {
        self.findings = findings
        self.dropped = dropped
    }
}

/// Decodes the Pass 1 response (SPEC §7.1). Lenient on extra keys, strict on enums:
/// a bad element is dropped and reported, only a malformed top level throws.
public enum Pass1Decoder {
    public static func decode(_ data: Data) throws -> Pass1Decoding {
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        var findings: [Finding] = []
        var dropped: [DroppedFinding] = []
        for (index, element) in envelope.findings.enumerated() {
            switch element.result {
            case .success(let finding):
                findings.append(finding)
            case .failure(let error):
                dropped.append(DroppedFinding(index: index, reason: error.reason))
            }
        }
        return Pass1Decoding(findings: findings, dropped: dropped)
    }

    private struct Envelope: Decodable {
        let findings: [LossyElement<Finding>]
    }

    private struct ElementError: Error {
        let reason: String
    }

    /// Never throws, so one bad array element cannot fail the whole array.
    private struct LossyElement<Value: Decodable>: Decodable {
        let result: Result<Value, ElementError>

        init(from decoder: any Decoder) {
            do {
                result = .success(try Value(from: decoder))
            } catch {
                result = .failure(ElementError(reason: String(describing: error)))
            }
        }
    }
}
