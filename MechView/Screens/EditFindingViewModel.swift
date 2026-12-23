import Foundation
import MechViewKit
import Observation

/// The fields of one finding while the mechanic edits them. Nothing is written until Save.
@MainActor @Observable
final class EditFindingViewModel: Identifiable {
    let id: String
    var component: String
    var severity: Severity
    var summary: String
    var measuredValue: String
    /// The finding already differs from the AI's answer, so there is something to reset.
    let isEdited: Bool
    /// The picture as it is on the report.
    let imageURL: URL?
    /// What the mechanic said, to check the text against.
    let transcript: String
    private(set) var errorMessage: String?
    private(set) var isSaving = false

    @ObservationIgnored private let report: ReportViewModel
    @ObservationIgnored private let original: Finding
    @ObservationIgnored private let start: FindingOverride

    init(report: ReportViewModel, original: Finding, card: ReportCard) {
        self.report = report
        self.original = original
        id = card.id
        component = card.component
        severity = card.severity
        summary = card.customerSummary
        measuredValue = card.measuredValue ?? ""
        isEdited = card.isEdited
        imageURL = card.imageURL
        transcript = card.transcript
        start = FindingOverride.make(
            original: original, component: card.component, severity: card.severity,
            customerSummary: card.customerSummary, measuredValue: card.measuredValue ?? "")
    }

    private var draft: FindingOverride {
        FindingOverride.make(
            original: original, component: component, severity: severity,
            customerSummary: summary, measuredValue: measuredValue)
    }

    var isDirty: Bool { draft != start }

    var canSave: Bool {
        !isSaving && !component.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func save() async -> Bool {
        guard canSave else { return false }
        return await write { try await self.report.saveFields(self.draft) }
    }

    func remove() async -> Bool {
        await write { try await self.report.markRemoved(self.id) }
    }

    func resetToOriginal() async -> Bool {
        await write { try await self.report.clearEdits(self.id) }
    }

    private func write(_ change: () async throws -> Void) async -> Bool {
        isSaving = true
        defer { isSaving = false }
        errorMessage = nil
        do {
            try await change()
            return true
        } catch {
            errorMessage = "Couldn't save your change. Try again."
            return false
        }
    }
}
