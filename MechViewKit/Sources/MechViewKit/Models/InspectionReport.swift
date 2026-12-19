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
