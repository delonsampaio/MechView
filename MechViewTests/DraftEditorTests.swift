import Foundation
import MechViewKit
import Testing
import UIKit
@testable import MechView

private final class MarkingAnnotator: Annotating, @unchecked Sendable {
    private let lock = NSLock()
    private var holdsNext = false
    private var held: CheckedContinuation<Void, Never>?

    /// The next drawing waits for `release()`.
    func holdNext() { lock.withLock { holdsNext = true } }
    var isHolding: Bool { lock.withLock { held != nil } }
    func release() {
        lock.withLock { let c = held; held = nil; return c }?.resume()
    }

    func annotate(frameJPEG: Data, box: NormalizedBox?, severity: Severity) async throws -> Data {
        let hold = lock.withLock { let h = holdsNext; holdsNext = false; return h }
        if hold { await withCheckedContinuation { c in lock.withLock { held = c } } }
        return frameJPEG + Data("|\(severity.rawValue)".utf8)
    }
}

/// Hands back the time as the picture, so a test can see which moment was read.
private final class FakeStrip: FrameStripReading, @unchecked Sendable {
    private let lock = NSLock()
    private var holdsNext = false
    private var held: CheckedContinuation<Void, Never>?
    var fails = false

    func holdNext() { lock.withLock { holdsNext = true } }
    var isHolding: Bool { lock.withLock { held != nil } }
    func release() {
        lock.withLock { let c = held; held = nil; return c }?.resume()
    }

    func thumbnail(original: URL, atSeconds seconds: Double) async throws -> Data { Data("t\(seconds)".utf8) }

    func frame(original: URL, atSeconds seconds: Double) async throws -> Data {
        let hold = lock.withLock { let h = holdsNext; holdsNext = false; return h }
        if hold { await withCheckedContinuation { c in lock.withLock { held = c } } }
        if fails { throw CocoaError(.fileReadCorruptFile) }
        return Data("frame\(seconds)".utf8)
    }
}

private actor ReportOnlyPipeline: PipelineControlling {
    let report: InspectionReport
    init(_ report: InspectionReport) { self.report = report }
    func start(run: UUID, config: GeminiRunConfig) async {}
    func rerunPass1(run: UUID, config: GeminiRunConfig) async {}
    func updates() async -> AsyncStream<RunState> { AsyncStream { $0.finish() } }
    func report(for run: UUID) async throws -> InspectionReport { report }
}

/// A rendered run with a red finding that has a box and a yellow one without.
@MainActor
private struct Rig {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("edit-tests-\(UUID().uuidString)")
    let store: FileInspectionStore
    let run: UUID
    let model: ReportViewModel
    let annotator = MarkingAnnotator()
    let strip = FakeStrip()

    init() async throws {
        store = FileInspectionStore(root: folder.appendingPathComponent("Inspections"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("a.mov")
        try Data([1]).write(to: source)
        run = try await store.createRun(copying: source, durationSeconds: 60).id
        _ = try await store.update(run) {
            $0.stage = .rendered
            $0.revision = 1
            $0.findingCount = 2
            $0.worstSeverity = .red
        }
        func finding(_ id: String, _ severity: Severity) -> Finding {
            Finding(
                id: id, component: "Part \(id)", severity: severity, category: .safety, timestampSeconds: 5,
                measuredValue: "3 mm", techTranscript: "t", customerSummary: "Summary \(id)", visualTargetHint: "h")
        }
        let report = InspectionReport(
            runID: run, createdAt: .now, modelID: "m",
            findings: [
                ReportFinding(finding: finding("f1", .red), hasArrow: true, box2d: [1, 2, 3, 4], usedTimestamp: 5),
                ReportFinding(finding: finding("f2", .yellow), hasArrow: false),
            ])
        try await store.write(try JSONEncoder().encode(report), .report(1), run: run)
        try await store.write(Data("pass1".utf8), .pass1(1), run: run)
        for id in ["f1", "f2"] {
            try await store.write(Data("raw".utf8), .frame(1, id), run: run)
            try await store.write(Data("old".utf8), .annotated(1, id), run: run)
        }
        model = ReportViewModel(
            runID: run, store: store, pipeline: ReportOnlyPipeline(report), annotator: annotator, frames: strip)
        await model.load()
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }
    var cards: [ReportCard] { model.sections.flatMap(\.cards) }
    func bytes(_ file: RunFile) async throws -> Data? { try await store.read(file, run: run) }
}

@MainActor
struct DraftEditorTests {
    @Test func savingShowsTheEditsResortsAndLeavesTheAIFilesAlone() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let report = try await rig.bytes(.report(1))
        let editor = try #require(rig.model.makeEditor(for: "f1"))
        #expect(!editor.isDirty && editor.canSave)
        editor.severity = .green
        editor.summary = "New words"
        editor.measuredValue = ""
        #expect(editor.isDirty)

        #expect(await editor.save())

        #expect(rig.cards.map(\.id) == ["f2", "f1"])
        let card = try #require(rig.cards.last)
        #expect(card.severity == .green && card.customerSummary == "New words" && card.measuredValue == nil)
        #expect(card.isEdited && !rig.cards[0].isEdited)
        #expect(card.annotatedURL == rig.store.url(for: .editedAnnotated(1, "f1", .green, [1, 2, 3, 4], nil, false), run: rig.run))
        #expect(card.imageURL == card.annotatedURL)
        #expect(try await rig.bytes(.editedAnnotated(1, "f1", .green, [1, 2, 3, 4], nil, false)) == Data("raw|green".utf8))
        #expect(try await rig.bytes(.report(1)) == report)
        #expect(try await rig.bytes(.pass1(1)) == Data("pass1".utf8))
        #expect(try await rig.bytes(.annotated(1, "f1")) == Data("old".utf8))
        #expect(try await rig.store.state(for: rig.run).worstSeverity == .yellow)
    }

    @Test func blankNameOrSummaryCannotBeSaved() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let editor = try #require(rig.model.makeEditor(for: "f1"))
        editor.component = "  "
        #expect(!editor.canSave)
        editor.component = "Pads"
        editor.summary = ""
        #expect(!editor.canSave)
        #expect(await editor.save() == false)
    }

    @Test func removeRestoreAndResetKeepWhatTheyShould() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let editor = try #require(rig.model.makeEditor(for: "f1"))
        editor.summary = "Mine"
        _ = await editor.save()

        let removal = try #require(rig.model.makeEditor(for: "f1"))
        #expect(await removal.remove())
        #expect(rig.cards.map(\.id) == ["f2"])
        #expect(rig.model.removed.map(\.id) == ["f1"])
        #expect(rig.model.counts.map(\.count) == [0, 1, 0])
        #expect(try await rig.store.state(for: rig.run).findingCount == 1)

        await rig.model.restore("f1")
        #expect(rig.model.removed.isEmpty)
        #expect(rig.cards.first?.customerSummary == "Mine")

        let again = try #require(rig.model.makeEditor(for: "f1"))
        #expect(again.isEdited)
        #expect(await again.resetToOriginal())
        #expect(rig.cards.first?.customerSummary == "Summary f1")
        #expect(rig.cards.first?.isEdited == false)
    }

    @Test func removingEverythingIsNotAnEmptyReport() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        for id in ["f1", "f2"] { _ = await rig.model.makeEditor(for: id)?.remove() }
        #expect(rig.model.sections.isEmpty)
        #expect(!rig.model.isEmpty)
    }

    @Test func aFailedSaveKeepsTheOldVersionAndSaysSo() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let editor = try #require(rig.model.makeEditor(for: "f2"))
        let folder = rig.store.url(for: .report(1), run: rig.run).deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        editor.summary = "Lost?"

        #expect(await editor.save() == false)

        #expect(editor.errorMessage != nil)
        #expect(rig.cards.first { $0.id == "f2" }?.customerSummary == "Summary f2")
    }

    @Test func twoRestoresAtOnceBothStick() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        for id in ["f1", "f2"] { _ = await rig.model.makeEditor(for: id)?.remove() }
        async let first: Void = rig.model.restore("f1")
        async let second: Void = rig.model.restore("f2")
        _ = await (first, second)
        #expect(rig.model.removed.isEmpty)
        #expect(rig.cards.count == 2)
    }

    @Test func aSlowOlderReloadCannotBringBackOlderContent() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        try await rig.store.saveEdits(
            ReportEdits(updatedAt: .now, overrides: [FindingOverride(findingID: "f1", severity: .green)]),
            revision: 1, run: rig.run)
        rig.annotator.holdNext()
        let slow = Task { await rig.model.reload() }
        while !rig.annotator.isHolding { await Task.yield() }
        try await rig.store.saveEdits(
            ReportEdits(updatedAt: .now, overrides: [FindingOverride(findingID: "f2", removed: true)]),
            revision: 1, run: rig.run)
        await rig.model.reload()
        rig.annotator.release()
        await slow.value
        #expect(rig.model.removed.map(\.id) == ["f2"])
        #expect(rig.cards.map(\.id) == ["f1"])
        #expect(rig.cards.first?.severity == .red)
    }

    @Test func aFailedRestoreSaysSo() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        _ = await rig.model.makeEditor(for: "f2")?.remove()
        let folder = rig.store.url(for: .report(1), run: rig.run).deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }

        await rig.model.restore("f2")

        #expect(rig.model.actionError != nil)
        #expect(rig.model.removed.map(\.id) == ["f2"])
    }

    @Test func unreadableEditsOrStateNeverShowTheAIText() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        try await rig.store.write(Data("{".utf8), .edits(1), run: rig.run)
        await rig.model.load()
        #expect({ if case .failed = rig.model.phase { true } else { false } }())
        #expect(rig.model.sections.isEmpty)
        #expect(try await rig.bytes(.edits(1)) == Data("{".utf8))

        try FileManager.default.removeItem(at: rig.store.url(for: .edits(1), run: rig.run))
        try FileManager.default.removeItem(
            at: rig.store.url(for: .report(1), run: rig.run).deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("state.json"))
        await rig.model.load()
        #expect({ if case .failed = rig.model.phase { true } else { false } }())
    }

    @Test func aMissingRecolouredPictureIsDrawnAgainOnLoad() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        try await rig.store.saveEdits(
            ReportEdits(updatedAt: .now, overrides: [FindingOverride(findingID: "f1", severity: .yellow)]),
            revision: 1, run: rig.run)
        await rig.model.load()
        #expect(try await rig.bytes(.editedAnnotated(1, "f1", .yellow, [1, 2, 3, 4], nil, false)) == Data("raw|yellow".utf8))
    }

    // MARK: Square and frame

    private func editor(_ rig: Rig, _ id: String = "f1") throws -> EditFindingViewModel {
        try #require(rig.model.makeEditor(for: id))
    }

    private func card(_ rig: Rig, _ id: String = "f1") throws -> ReportCard {
        try #require(rig.cards.first { $0.id == id })
    }

    @Test func aNewFrameIsStoredAndUsedForBothPictures() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let report = try await rig.bytes(.report(1))
        let first = try editor(rig)
        first.frame = PickedFrame(timestamp: 7.25, jpeg: Data("new".utf8))
        first.squareBox = [100, 100, 300, 300]
        #expect(first.isDirty)
        #expect(await first.save())

        let picked = try card(rig)
        #expect(picked.rawURL == rig.store.url(for: .editedFrame(1, "f1", 7250), run: rig.run))
        #expect(picked.imageURL == rig.store.url(
            for: .editedAnnotated(1, "f1", .red, [100, 100, 300, 300], 7250, true), run: rig.run))
        #expect(picked.box?.array == [100, 100, 300, 300] && picked.timestamp == 7.25 && picked.isExactBox)
        #expect(try await rig.bytes(.editedFrame(1, "f1", 7250)) == Data("new".utf8))
        #expect(try await rig.bytes(.editedAnnotated(1, "f1", .red, [100, 100, 300, 300], 7250, true))
            == Data("new|red".utf8))
        #expect(try await rig.bytes(.frame(1, "f1")) == Data("raw".utf8))
        #expect(try await rig.bytes(.annotated(1, "f1")) == Data("old".utf8))
        #expect(try await rig.bytes(.report(1)) == report)
    }

    @Test func savingTextKeepsTheSquareAndFrame() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let first = try editor(rig)
        first.frame = PickedFrame(timestamp: 7.25, jpeg: Data("new".utf8))
        first.squareBox = [100, 100, 300, 300]
        #expect(await first.save())

        let second = try editor(rig)
        #expect(!second.isDirty)
        second.summary = "Other words"
        #expect(await second.save())

        let saved = try card(rig)
        #expect(saved.box?.array == [100, 100, 300, 300] && saved.timestamp == 7.25)
        #expect(saved.rawURL == rig.store.url(for: .editedFrame(1, "f1", 7250), run: rig.run))
    }

    @Test func removingTheSquareShowsThePlainFrame() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let first = try editor(rig)
        first.squareBox = []
        #expect(await first.save())

        let plain = try card(rig)
        #expect(plain.box == nil && !plain.hasArrow && plain.annotatedURL == nil)
        #expect(plain.imageURL == rig.store.url(for: .frame(1, "f1"), run: rig.run))
    }

    @Test func aFailedFrameWriteLeavesTheReportUnchanged() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        // A file where the edits folder belongs, so the frame can't be written.
        let blocker = rig.store.url(for: .frame(1, "f1"), run: rig.run)
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("edits")
        try Data([1]).write(to: blocker)
        let first = try editor(rig)
        first.frame = PickedFrame(timestamp: 7.25, jpeg: Data("new".utf8))

        #expect(await first.save() == false)
        #expect(try await rig.bytes(.edits(1)) == nil)
        #expect(try card(rig).timestamp == 5)
    }

    @Test func resetBringsBackTheAIPicture() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let first = try editor(rig)
        first.frame = PickedFrame(timestamp: 7.25, jpeg: Data("new".utf8))
        first.squareBox = []
        #expect(await first.save())
        #expect(await try editor(rig).resetToOriginal())

        let back = try card(rig)
        #expect(back.box?.array == [1, 2, 3, 4] && back.timestamp == 5 && !back.isExactBox)
        #expect(back.imageURL == rig.store.url(for: .annotated(1, "f1"), run: rig.run))
    }

    // MARK: Adjuster

    private func realFrame(_ rig: Rig) async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 1000), format: format)
            .jpegData(withCompressionQuality: 0.8) { $0.fill(CGRect(x: 0, y: 0, width: 1000, height: 1000)) }
        try await rig.store.write(jpeg, .frame(1, "f1"), run: rig.run)
    }

    private func adjuster(_ editor: EditFindingViewModel) async throws -> SquareAdjusterModel {
        let adjuster = try #require(editor.makeAdjuster())
        await adjuster.load()
        return adjuster
    }

    @Test func theStripCoversFiveSecondsEachSideInsideTheVideo() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let model = try await adjuster(try editor(rig))
        #expect(model.times.first == 0 && model.times.last == 10 && model.times.count == 41)
        #expect(model.selectedTime == 5)
    }

    @Test func itOpensOnTheSquareAsDrawnAndDoneAloneChangesNothing() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        try await realFrame(rig)
        let edit = try editor(rig)
        let model = try await adjuster(edit)
        // The AI's tiny box is drawn padded to the minimum outline.
        let shown = try #require(model.box)
        #expect(shown[2] - shown[0] >= 190 && shown[3] - shown[1] >= 190)

        await edit.apply(model)

        #expect(edit.squareBox == nil && edit.frame == nil && !edit.isDirty)
    }

    @Test func aMovedSquareAndAPickedFrameReachTheEditor() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        try await realFrame(rig)
        let edit = try editor(rig)
        let model = try await adjuster(edit)
        model.setBox([10, 20, 300, 400])
        await model.select(7.25)

        await edit.apply(model)

        #expect(edit.squareBox == [10, 20, 300, 400])
        #expect(edit.frame == PickedFrame(timestamp: 7.25, jpeg: Data("frame7.25".utf8)))
        #expect(edit.isDirty && edit.preview != nil)
    }

    @Test func removingAndAddingTheSquare() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        try await realFrame(rig)
        let edit = try editor(rig)
        let model = try await adjuster(edit)
        model.removeSquare()
        await edit.apply(model)
        #expect(edit.squareBox == [])

        let again = try await adjuster(edit)
        #expect(again.box == nil)
        again.addSquare()
        #expect(again.box == SquareGeometry.newSquare)
    }

    @Test func noVideoMeansNoStrip() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        try FileManager.default.removeItem(at: rig.store.url(for: .original("original.mov"), run: rig.run))
        let model = try await adjuster(try editor(rig))
        #expect(model.times.isEmpty && model.photo != nil)
    }

    @Test func aSlowOlderPickDoesNotReplaceANewerOne() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let model = try await adjuster(try editor(rig))
        rig.strip.holdNext()
        let slow = Task { await model.select(6) }
        while !rig.strip.isHolding { await Task.yield() }
        await model.select(7)
        rig.strip.release()
        await slow.value
        #expect(model.selectedTime == 7 && model.photo == Data("frame7.0".utf8))
    }

    @Test func aFrameThatCannotBeReadKeepsTheCurrentOne() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let model = try await adjuster(try editor(rig))
        let before = model.photo
        rig.strip.fails = true
        await model.select(7)
        #expect(model.selectedTime == 5 && model.photo == before && model.errorMessage != nil)
    }

    @Test func aMissingStoredFrameSaysSoAndAPickRepairsIt() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let edit = try editor(rig)
        try FileManager.default.removeItem(at: rig.store.url(for: .frame(1, "f1"), run: rig.run))
        let model = try await adjuster(edit)
        #expect(model.isPhotoMissing && model.photo == nil && !model.times.isEmpty)
        await model.select(7)
        #expect(!model.isPhotoMissing && model.photo == Data("frame7.0".utf8))
    }

    @Test func goingBackToTheStartingFrameIsNotAChange() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let edit = try editor(rig)
        let model = try await adjuster(edit)
        await model.select(7)
        await model.select(5)
        #expect(!model.frameChanged)
        await edit.apply(model)
        #expect(edit.frame == nil && !edit.isDirty)
    }

    @Test func thePreviewFollowsALaterColourChange() async throws {
        let rig = try await Rig()
        defer { rig.cleanUp() }
        let edit = try editor(rig)
        let model = try await adjuster(edit)
        model.setBox([10, 20, 300, 400])
        await edit.apply(model)
        #expect(edit.preview == Data("raw|red".utf8))
        edit.severity = .green
        await edit.refreshPreview()
        #expect(edit.preview == Data("raw|green".utf8))
    }
}
