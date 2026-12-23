import Foundation

/// `r<N>/edits.json`: the mechanic's changes to one revision's report. The AI's files are never touched.
public struct ReportEdits: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var updatedAt: Date
    public var overrides: [FindingOverride]

    public init(schemaVersion: Int = 1, updatedAt: Date, overrides: [FindingOverride] = []) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.overrides = overrides
    }

    public subscript(findingID id: String) -> FindingOverride? {
        overrides.first { $0.findingID == id }
    }

    /// Replaces the finding's entry; an override that changes nothing removes it.
    public mutating func set(_ override: FindingOverride) {
        overrides.removeAll { $0.findingID == override.findingID }
        if !override.isEmpty { overrides.append(override) }
    }
}

public struct MergedFinding: Sendable, Equatable {
    public let entry: ReportFinding
    public let isEdited: Bool
    /// The mechanic set this square, so it is drawn exactly, with no added room.
    public let isExactBox: Bool
}

/// A report as the mechanic left it.
public struct MergedReport: Sendable, Equatable {
    public let findings: [MergedFinding]
    public let removed: [MergedFinding]

    public var count: Int { findings.count }
    public var worstSeverity: Severity? { findings.first?.entry.finding.severity }
}

extension ReportEdits {
    public static func merge(_ report: InspectionReport, with edits: ReportEdits) -> MergedReport {
        var removed: [MergedFinding] = []
        var kept: [String: MergedFinding] = [:]
        var findings: [Finding] = []
        for entry in report.findings {
            var entry = entry
            let override = edits[findingID: entry.finding.id]
            var isExactBox = false
            if let override {
                entry.finding.severity = override.severity ?? entry.finding.severity
                entry.finding.component = override.component ?? entry.finding.component
                entry.finding.customerSummary = override.customerSummary ?? entry.finding.customerSummary
                if let measured = override.measuredValue {
                    entry.finding.measuredValue = measured.isEmpty ? nil : measured
                }
                if let square = override.squareBox {
                    if square.isEmpty {
                        entry.box2d = nil
                        entry.hasArrow = false
                    } else if let box = NormalizedBox(array: square) {
                        entry.box2d = box.array
                        entry.hasArrow = true
                        isExactBox = true
                    }
                }
                entry.usedTimestamp = override.frameTimestamp ?? entry.usedTimestamp
            }
            let merged = MergedFinding(entry: entry, isEdited: override != nil, isExactBox: isExactBox)
            if override?.removed == true {
                removed.append(merged)
            } else {
                kept[entry.finding.id] = merged
                findings.append(entry.finding)
            }
        }
        return MergedReport(findings: FindingSorter.sorted(findings).compactMap { kept[$0.id] }, removed: removed)
    }
}

extension InspectionStore {
    /// `nil` when nothing was edited. Throws when the file is there but can't be read, so a caller
    /// never mistakes damaged edits for no edits.
    public func edits(revision: Int, run: UUID) async throws -> ReportEdits? {
        guard let data = try await read(.edits(revision), run: run) else { return nil }
        return try JSONDecoder().decode(ReportEdits.self, from: data)
    }

    public func saveEdits(_ edits: ReportEdits, revision: Int, run: UUID) async throws {
        try await write(try JSONEncoder().encode(edits), .edits(revision), run: run)
    }
}
