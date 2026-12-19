import Foundation

/// A finding plus whether an arrow was drawn on its annotated image.
public struct ReportFinding: Codable, Sendable, Equatable {
    public var finding: Finding
    public var hasArrow: Bool

    public init(finding: Finding, hasArrow: Bool) {
        self.finding = finding
        self.hasArrow = hasArrow
    }
}

/// The versioned report wrapper written to `r<N>/report.json` (SPEC section 5.2).
public struct InspectionReport: Codable, Sendable {
    public var schemaVersion: Int
    public var runID: UUID
    public var createdAt: Date
    public var modelID: String
    public var findings: [ReportFinding]

    public init(
        schemaVersion: Int = 1,
        runID: UUID,
        createdAt: Date,
        modelID: String,
        findings: [ReportFinding]
    ) {
        self.schemaVersion = schemaVersion
        self.runID = runID
        self.createdAt = createdAt
        self.modelID = modelID
        self.findings = findings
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
        let boxes = Dictionary(outcomes.map { ($0.findingID, $0.box) }, uniquingKeysWith: { first, _ in first })
        let entries = FindingSorter.sorted(findings).map { finding in
            ReportFinding(finding: finding, hasArrow: (boxes[finding.id] ?? nil) != nil)
        }
        return InspectionReport(runID: runID, createdAt: createdAt, modelID: modelID, findings: entries)
    }
}
