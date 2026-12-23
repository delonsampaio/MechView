import Foundation
import Testing
@testable import MechViewKit

private func finding(_ id: String, _ severity: Severity, measured: String? = "3 mm") -> Finding {
    Finding(
        id: id, component: "Brake pads", severity: severity, category: .safety, timestampSeconds: 5,
        measuredValue: measured, techTranscript: "t", customerSummary: "Pads are thin.", visualTargetHint: "pad")
}

private func report(_ findings: [Finding]) -> InspectionReport {
    InspectionReport(
        runID: UUID(), createdAt: Date(timeIntervalSince1970: 0), modelID: "m",
        findings: findings.map { ReportFinding(finding: $0, hasArrow: false) })
}

private func edits(_ overrides: [FindingOverride]) -> ReportEdits {
    ReportEdits(updatedAt: Date(timeIntervalSince1970: 1), overrides: overrides)
}

struct ReportEditsTests {
    @Test func makeKeepsOnlyWhatChanged() {
        let original = finding("f1", .red)
        let same = FindingOverride.make(
            original: original, component: " Brake pads ", severity: .red,
            customerSummary: "Pads are thin.\n", measuredValue: "3 mm")
        #expect(same.isEmpty)
        let changed = FindingOverride.make(
            original: original, component: "Brake pads", severity: .yellow,
            customerSummary: "Pads are low.", measuredValue: "  ")
        #expect(changed.component == nil)
        #expect(changed.severity == .yellow)
        #expect(changed.customerSummary == "Pads are low.")
        #expect(changed.measuredValue == "")  // cleared
        #expect(FindingOverride.make(
            original: finding("f1", .red, measured: nil), component: "Brake pads", severity: .red,
            customerSummary: "Pads are thin.", measuredValue: "").isEmpty)
    }

    @Test func settingAnEmptyOverrideDropsTheEntry() {
        var e = edits([])
        e.set(FindingOverride(findingID: "f1", severity: .green))
        #expect(e[findingID: "f1"]?.severity == .green)
        e.set(FindingOverride(findingID: "f1"))
        #expect(e.overrides.isEmpty)
    }

    @Test func mergeRecoloursReordersAndSplitsOffRemoved() {
        let merged = ReportEdits.merge(
            report([finding("f1", .red), finding("f2", .yellow), finding("f3", .green)]),
            with: edits([
                FindingOverride(findingID: "f1", severity: .green),
                FindingOverride(findingID: "f2", measuredValue: ""),
                FindingOverride(findingID: "f3", removed: true),
                FindingOverride(findingID: "ghost", removed: true),
            ]))
        #expect(merged.findings.map(\.entry.finding.id) == ["f2", "f1"])
        #expect(merged.findings.map(\.isEdited) == [true, true])
        #expect(merged.findings[0].entry.finding.measuredValue == nil)
        #expect(merged.removed.map(\.entry.finding.id) == ["f3"])
        #expect(merged.count == 2)
        #expect(merged.worstSeverity == .yellow)
    }

    @Test func noEditsLeavesTheReportAlone() {
        let original = report([finding("f1", .red)])
        let merged = ReportEdits.merge(original, with: edits([]))
        #expect(merged.findings.map(\.entry) == original.findings)
        #expect(merged.findings.map(\.isEdited) == [false])
    }

    @Test func storeReadsMissingAsNilAndCorruptAsAnErrorAndKeepsEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("edits-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileInspectionStore(root: root.appendingPathComponent("runs"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("a.mov")
        try Data([1]).write(to: source)
        let run = try await store.createRun(copying: source, durationSeconds: 10).id

        #expect(try await store.edits(revision: 1, run: run) == nil)
        let saved = edits([FindingOverride(findingID: "f1", severity: .green, removed: true, measuredValue: "")])
        try await store.saveEdits(saved, revision: 1, run: run)
        #expect(try await store.edits(revision: 1, run: run) == saved)
        try await store.removeDerivedFiles(revision: 1, run: run)
        #expect(try await store.edits(revision: 1, run: run) == saved)

        try await store.write(Data("{".utf8), .edits(1), run: run)
        await #expect(throws: (any Error).self) { try await store.edits(revision: 1, run: run) }
    }

    @Test func editedPictureNameFollowsColourAndBoxAndStaysInsideTheRun() {
        #expect(RunFile.edits(2).relativePath == "r2/edits.json")
        #expect(RunFile.editedAnnotated(2, "f1", .green, [1, 2, 3, 4], nil, false).relativePath
            == "r2/edits/annotated/f1-green-1-2-3-4.jpg")
        #expect(!RunFile.editedAnnotated(2, "../x", .red, [], nil, false).relativePath.contains(".."))
    }
}

struct ReportEditsPictureTests {
    private func boxed(_ edit: FindingOverride) -> MergedFinding {
        let entry = ReportFinding(
            finding: finding("f1", .red), hasArrow: true, box2d: [100, 100, 200, 200], usedTimestamp: 5)
        let report = InspectionReport(
            runID: UUID(), createdAt: Date(timeIntervalSince1970: 0), modelID: "m", findings: [entry])
        return ReportEdits.merge(report, with: edits([edit])).findings[0]
    }

    @Test func aSetSquareReplacesTheBoxAndIsExact() {
        let merged = boxed(FindingOverride(findingID: "f1", squareBox: [300, 300, 500, 500]))
        #expect(merged.entry.box2d == [300, 300, 500, 500])
        #expect(merged.entry.hasArrow)
        #expect(merged.isExactBox)
        #expect(merged.isEdited)
    }

    @Test func anEmptySquareRemovesBoxAndArrow() {
        let merged = boxed(FindingOverride(findingID: "f1", squareBox: []))
        #expect(merged.entry.box2d == nil)
        #expect(!merged.entry.hasArrow)
        #expect(!merged.isExactBox)
    }

    @Test func aNewFrameChangesOnlyTheTimestamp() {
        let merged = boxed(FindingOverride(findingID: "f1", frameTimestamp: 7.25))
        #expect(merged.entry.usedTimestamp == 7.25)
        #expect(merged.entry.box2d == [100, 100, 200, 200])
        #expect(!merged.isExactBox)
    }

    @Test func aSquareThatIsNotFourValuesInRangeIsIgnored() {
        for bad in [[1, 2, 3], [0, 0, 2000, 10], [500, 500, 400, 600]] {
            let merged = boxed(FindingOverride(findingID: "f1", squareBox: bad))
            #expect(merged.entry.box2d == [100, 100, 200, 200])
            #expect(!merged.isExactBox)
        }
    }

    @Test func pictureEditsAreNotEmptyAndOldFilesStillDecode() throws {
        #expect(!FindingOverride(findingID: "f1", squareBox: []).isEmpty)
        #expect(!FindingOverride(findingID: "f1", frameTimestamp: 1).isEmpty)
        let old = #"{"findingID":"f1","severity":"green"}"#
        let decoded = try JSONDecoder().decode(FindingOverride.self, from: Data(old.utf8))
        #expect(decoded.squareBox == nil && decoded.frameTimestamp == nil)
    }

    @Test func pictureFilesGetTheirOwnNames() {
        #expect(RunFile.editedFrame(2, "f1", 7250).relativePath == "r2/edits/frames/f1-7250.jpg")
        let box = [1, 2, 3, 4]
        let names = [
            RunFile.editedAnnotated(2, "f1", .red, box, nil, false),
            RunFile.editedAnnotated(2, "f1", .red, box, 7250, false),
            RunFile.editedAnnotated(2, "f1", .red, box, nil, true),
        ].map(\.relativePath)
        #expect(Set(names).count == 3)
    }
}
