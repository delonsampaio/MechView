import Foundation

public enum Severity: String, Codable, Sendable, CaseIterable {
    case red, yellow, green
}

public enum FindingCategory: String, Codable, Sendable, CaseIterable {
    case safety, reliability, maintenance
}

/// One inspection finding as returned by Pass 1 (SPEC §7.1).
public struct Finding: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var component: String
    public var severity: Severity
    public var category: FindingCategory
    public var timestampSeconds: Double
    public var measuredValue: String?
    public var dtcCodes: [String]
    public var techTranscript: String
    public var customerSummary: String
    public var visualTargetHint: String

    public init(
        id: String,
        component: String,
        severity: Severity,
        category: FindingCategory,
        timestampSeconds: Double,
        measuredValue: String? = nil,
        dtcCodes: [String] = [],
        techTranscript: String,
        customerSummary: String,
        visualTargetHint: String
    ) {
        self.id = id
        self.component = component
        self.severity = severity
        self.category = category
        self.timestampSeconds = timestampSeconds
        self.measuredValue = measuredValue
        self.dtcCodes = dtcCodes
        self.techTranscript = techTranscript
        self.customerSummary = customerSummary
        self.visualTargetHint = visualTargetHint
    }

    private enum CodingKeys: String, CodingKey {
        case id, component, severity, category
        case timestampSeconds = "timestamp_seconds"
        case measuredValue = "measured_value"
        case dtcCodes = "dtc_codes"
        case techTranscript = "tech_transcript"
        case customerSummary = "customer_summary"
        case visualTargetHint = "visual_target_hint"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // The model's id is never used (the client assigns f1, f2, ...), so a bad one must not drop the finding.
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        component = try c.decode(String.self, forKey: .component)
        severity = try c.decode(Severity.self, forKey: .severity)
        category = try c.decode(FindingCategory.self, forKey: .category)
        timestampSeconds = try c.decode(Double.self, forKey: .timestampSeconds)
        measuredValue = try c.decodeIfPresent(String.self, forKey: .measuredValue)
        dtcCodes = try c.decodeIfPresent([String].self, forKey: .dtcCodes) ?? []
        techTranscript = try c.decode(String.self, forKey: .techTranscript)
        customerSummary = try c.decode(String.self, forKey: .customerSummary)
        visualTargetHint = try c.decode(String.self, forKey: .visualTargetHint)
    }
}
