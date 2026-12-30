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
    /// The mileage the mechanic said aloud, if any. A suggestion only, never filled in by itself.
    public var odometer: String?
    /// The total mileage read off the dashboard, and when it was on screen. Also only a suggestion.
    public var shownOdometer: String?
    public var odometerSeconds: Double?

    public init(
        findings: [Finding], dropped: [DroppedFinding], odometer: String? = nil, shownOdometer: String? = nil,
        odometerSeconds: Double? = nil
    ) {
        self.findings = findings
        self.dropped = dropped
        self.odometer = odometer
        self.shownOdometer = shownOdometer
        self.odometerSeconds = odometerSeconds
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
        // Only words with a number in them count; anything else means none was said.
        func mileage(_ element: LossyElement<String>?) -> String? {
            let text = (try? element?.result.get())?.trimmingCharacters(in: .whitespacesAndNewlines)
            return text?.contains(where: \.isNumber) == true ? text : nil
        }
        let seconds = try? envelope.odometerSeconds?.result.get()
        return Pass1Decoding(
            findings: findings, dropped: dropped, odometer: mileage(envelope.odometer),
            shownOdometer: mileage(envelope.shownOdometer),
            odometerSeconds: seconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil })
    }

    private struct Envelope: Decodable {
        let findings: [LossyElement<Finding>]
        /// Lossy too: a wrong type here must not fail the findings.
        let odometer: LossyElement<String>?
        let shownOdometer: LossyElement<String>?
        let odometerSeconds: LossyElement<Double>?

        enum CodingKeys: String, CodingKey {
            case findings, odometer
            case shownOdometer = "odometer_shown"
            case odometerSeconds = "odometer_timestamp_seconds"
        }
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
