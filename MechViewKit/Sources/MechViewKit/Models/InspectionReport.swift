import Foundation

/// A finding plus whether an arrow was drawn on its annotated image.
public struct ReportFinding: Codable, Sendable, Equatable {
    public var finding: Finding
    public var hasArrow: Bool
    /// The located box from Pass 2, `[ymin, xmin, ymax, xmax]` in 0...1000 (same convention as `Pass2Result`).
    /// Nil when there is none, and then not encoded.
    public var box2d: [Int]?
    /// The timestamp of the frame the box belongs to (`frames/<id>.jpg`). Nil for reports written before this field existed.
    public var usedTimestamp: Double?

    private enum CodingKeys: String, CodingKey {
        case finding, hasArrow
        case box2d = "box_2d"
        case usedTimestamp
    }

    public init(finding: Finding, hasArrow: Bool, box2d: [Int]? = nil, usedTimestamp: Double? = nil) {
        self.finding = finding
        self.hasArrow = hasArrow
        self.box2d = box2d
        self.usedTimestamp = usedTimestamp
    }
}

/// The versioned report wrapper written to `r<N>/report.json` (SPEC section 5.2).
public struct InspectionReport: Codable, Sendable {
    public var schemaVersion: Int
    public var runID: UUID
    public var createdAt: Date
    public var modelID: String
    public var findings: [ReportFinding]
    /// Enterprise scoping (SPEC section 15). Nil means local, single device. Not populated in M1.
    public var scope: InspectionScope?

    public init(
        schemaVersion: Int = 1,
        runID: UUID,
        createdAt: Date,
        modelID: String,
        findings: [ReportFinding],
        scope: InspectionScope? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.runID = runID
        self.createdAt = createdAt
        self.modelID = modelID
        self.findings = findings
        self.scope = scope
    }
}

extension InspectionReport {
    /// Builds the report for one revision: findings in report order (Red, Yellow, Green, then
    /// Safety, Reliability, Maintenance), each flagged with whether its callout arrow was drawn.
    /// `hasArrow` is true only when the finding's Pass 2 outcome has a box; a finding with no
    /// outcome, a failed outcome or no box is still included, without an arrow.
    public static func make(
        runID: UUID,
        createdAt: Date,
        modelID: String,
        findings: [Finding],
        outcomes: [Pass2Outcome]
    ) -> InspectionReport {
        let byID = Dictionary(outcomes.map { ($0.findingID, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = FindingSorter.sorted(findings).map { finding -> ReportFinding in
            guard let outcome = byID[finding.id] else { return ReportFinding(finding: finding, hasArrow: false) }
            return ReportFinding(
                finding: finding,
                hasArrow: outcome.box != nil,
                box2d: outcome.box?.array,
                usedTimestamp: outcome.usedTimestamp
            )
        }
        return InspectionReport(runID: runID, createdAt: createdAt, modelID: modelID, findings: entries)
    }
}
