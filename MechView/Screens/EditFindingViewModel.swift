import Foundation
import MechViewKit
import Observation
import UIKit

/// A moment of the video the mechanic picked, not yet saved.
struct PickedFrame: Equatable, Sendable {
    let timestamp: Double
    let jpeg: Data
}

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
    /// `nil` leaves the AI's square, `[]` removes it, four values set it.
    var squareBox: [Int]?
    /// A newly picked frame; `nil` keeps whatever is saved.
    var frame: PickedFrame?
    /// The picture as it will look, once the adjuster changed something.
    private(set) var preview: Data? {
        didSet { previewImage = preview.flatMap(UIImage.init(data:)) }
    }
    private(set) var previewImage: UIImage?
    /// The adjusted frame and square, to redraw the preview in another colour.
    @ObservationIgnored private var adjusted: (photo: Data, box: [Int]?)?
    private(set) var errorMessage: String?
    private(set) var isSaving = false

    @ObservationIgnored private let report: ReportViewModel
    @ObservationIgnored private let original: Finding
    @ObservationIgnored private let start: FindingOverride

    /// The saved override's frame time, kept unless a new frame is picked.
    @ObservationIgnored private let savedTimestamp: Double?

    init(report: ReportViewModel, original: Finding, card: ReportCard, saved: FindingOverride?) {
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
        squareBox = saved?.squareBox
        savedTimestamp = saved?.frameTimestamp
        var start = FindingOverride.make(
            original: original, component: card.component, severity: card.severity,
            customerSummary: card.customerSummary, measuredValue: card.measuredValue ?? "")
        start.squareBox = saved?.squareBox
        start.frameTimestamp = saved?.frameTimestamp
        self.start = start
    }

    /// `nil` when the finding has no photo to work on.
    func makeAdjuster() -> SquareAdjusterModel? {
        guard imageURL != nil else { return nil }
        return report.makeAdjuster(for: original, squareBox: squareBox, pending: frame, severity: severity)
    }

    /// Takes over what was changed in the adjuster.
    func apply(_ adjuster: SquareAdjusterModel) async {
        if adjuster.boxChanged { squareBox = adjuster.box ?? [] }
        if adjuster.frameChanged, let photo = adjuster.photo {
            frame = PickedFrame(timestamp: adjuster.selectedTime, jpeg: photo)
        }
        guard adjuster.boxChanged || adjuster.frameChanged, let photo = adjuster.photo else { return }
        adjusted = (photo, adjuster.box)
        await refreshPreview()
    }

    func refreshPreview() async {
        guard let adjusted else { return }
        let wanted = severity
        let drawn = await report.preview(adjusted.photo, box: adjusted.box, severity: wanted)
        if wanted == severity { preview = drawn }
    }

    private var draft: FindingOverride {
        var draft = FindingOverride.make(
            original: original, component: component, severity: severity,
            customerSummary: summary, measuredValue: measuredValue)
        draft.squareBox = squareBox
        draft.frameTimestamp = frame?.timestamp ?? savedTimestamp
        return draft
    }

    var isDirty: Bool { draft != start }

    var canSave: Bool {
        !isSaving && !component.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func save() async -> Bool {
        guard canSave else { return false }
        return await write { try await self.report.saveFields(self.draft, frameJPEG: self.frame?.jpeg) }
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
