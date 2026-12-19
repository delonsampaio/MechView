import Testing
import Foundation
@testable import MechViewKit

private struct InjectedFailure: Error {}

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("mechview-store-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func withTempDir(_ body: (URL) async throws -> Void) async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    try await body(dir)
}

private func makeSource(in dir: URL, name: String = "clip.mp4", contents: String = "video-bytes") throws -> URL {
    let url = dir.appendingPathComponent(name)
    try Data(contents.utf8).write(to: url)
    return url
}

private func contents(of dir: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
}

struct FileInspectionStoreTests {
    @Test func createRunCopiesOriginalKeepingExtension() async throws {
        try await withTempDir { dir in
            let source = try makeSource(in: dir)
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            let run = try await store.createRun(copying: source, durationSeconds: 42)

            #expect(run.stage == .saved)
            #expect(run.originalFileName == "original.mp4")
            let copy = store.url(for: .original(run.originalFileName), run: run.id)
            #expect(copy.lastPathComponent == "original.mp4")
            #expect(try Data(contentsOf: copy) == Data("video-bytes".utf8))
            // Copied, never moved.
            #expect(FileManager.default.fileExists(atPath: source.path))
            // No temp files left in the run folder.
            #expect(contents(of: copy.deletingLastPathComponent()) == ["original.mp4", "state.json"])
        }
    }

    @Test func createRunKeepsOtherExtensions() async throws {
        try await withTempDir { dir in
            let source = try makeSource(in: dir, name: "IMG_0001.MOV")
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            let run = try await store.createRun(copying: source, durationSeconds: 10)
            #expect(run.originalFileName == "original.MOV")
        }
    }

    @Test func createRunStoresDuration() async throws {
        try await withTempDir { dir in
            let source = try makeSource(in: dir)
            let root = dir.appendingPathComponent("Inspections")
            let store = FileInspectionStore(root: root)
            let run = try await store.createRun(copying: source, durationSeconds: 73.5)
            #expect(run.durationSeconds == 73.5)

            let reopened = FileInspectionStore(root: root)
            #expect(try await reopened.state(for: run.id).durationSeconds == 73.5)
            // It is on disk in state.json.
            let raw = try Data(contentsOf: root.appendingPathComponent(run.id.uuidString).appendingPathComponent("state.json"))
            let object = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
            #expect(object["durationSeconds"] as? Double == 73.5)
        }
    }

    @Test func createRunWithMissingSourceThrowsAndLeavesNoRunFolder() async throws {
        try await withTempDir { dir in
            let root = dir.appendingPathComponent("Inspections")
            let store = FileInspectionStore(root: root)
            await #expect(throws: (any Error).self) {
                _ = try await store.createRun(copying: dir.appendingPathComponent("nope.mp4"), durationSeconds: 5)
            }
            #expect(contents(of: root).isEmpty)
        }
    }

    @Test func writesAreAtomic() async throws {
        try await withTempDir { dir in
            let root = dir.appendingPathComponent("Inspections")
            let source = try makeSource(in: dir)
            let normal = FileInspectionStore(root: root)
            let run = try await normal.createRun(copying: source, durationSeconds: 30)
            try await normal.write(Data("old".utf8), .compressed, run: run.id)

            // Same root, but every write fails after its temp file has been created.
            let failing = FileInspectionStore(root: root, afterTempWrite: { _ in throw InjectedFailure() })
            let folder = failing.url(for: .compressed, run: run.id).deletingLastPathComponent()
            let before = contents(of: folder)

            await #expect(throws: InjectedFailure.self) {
                try await failing.write(Data("new".utf8), .compressed, run: run.id)
            }
            #expect(try await normal.read(.compressed, run: run.id) == Data("old".utf8))
            #expect(contents(of: folder) == before)

            // A failed save leaves the old state.json and no temp file either.
            var changed = run
            changed.stage = .compressed
            await #expect(throws: InjectedFailure.self) { try await failing.save(changed) }
            #expect(try await normal.state(for: run.id).stage == .saved)
            #expect(contents(of: folder) == before)
        }
    }

    @Test func atomicWriteOverwritesExistingFile() async throws {
        try await withTempDir { dir in
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            let run = try await store.createRun(copying: try makeSource(in: dir), durationSeconds: 5)
            try await store.write(Data("one".utf8), .pass1(1), run: run.id)
            try await store.write(Data("two".utf8), .pass1(1), run: run.id)
            #expect(try await store.read(.pass1(1), run: run.id) == Data("two".utf8))
            let folder = store.url(for: .pass1(1), run: run.id).deletingLastPathComponent()
            #expect(contents(of: folder) == ["pass1.json"])
        }
    }

    @Test func readReturnsNilForMissingFile() async throws {
        try await withTempDir { dir in
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            let run = try await store.createRun(copying: try makeSource(in: dir), durationSeconds: 5)
            #expect(try await store.read(.report(1), run: run.id) == nil)
        }
    }

    @Test func beginRevisionCreatesNewFolderAndKeepsOld() async throws {
        try await withTempDir { dir in
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            let run = try await store.createRun(copying: try makeSource(in: dir), durationSeconds: 60)

            let first = try await store.beginRevision(for: run.id, config: GeminiRunConfig())
            #expect(first == 1)
            try await store.write(Data("pass1-r1".utf8), .pass1(1), run: run.id)

            var other = GeminiRunConfig()
            other.fps = 2.0
            let second = try await store.beginRevision(for: run.id, config: other)
            #expect(second == 2)

            let runFolder = store.url(for: .compressed, run: run.id).deletingLastPathComponent()
            #expect(contents(of: runFolder).contains("r1"))
            #expect(contents(of: runFolder).contains("r2"))
            #expect(try await store.read(.pass1(1), run: run.id) == Data("pass1-r1".utf8))
            #expect(try await store.read(.pass1(2), run: run.id) == nil)
            #expect(try await store.state(for: run.id).revision == 2)

            let config1 = try #require(try await store.read(.config(1), run: run.id))
            let config2 = try #require(try await store.read(.config(2), run: run.id))
            #expect(try JSONDecoder().decode(GeminiRunConfig.self, from: config1).fps == 1.0)
            #expect(try JSONDecoder().decode(GeminiRunConfig.self, from: config2).fps == 2.0)
        }
    }

    @Test func fiftyConcurrentUpdatesLoseNoChange() async throws {
        try await withTempDir { dir in
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            let run = try await store.createRun(copying: try makeSource(in: dir), durationSeconds: 60)

            let results = try await withThrowingTaskGroup(of: Int.self) { group in
                for _ in 0..<50 {
                    group.addTask {
                        let state = try await store.update(run.id) { $0.findingCount = ($0.findingCount ?? 0) + 1 }
                        return try #require(state.findingCount)
                    }
                }
                var seen: [Int] = []
                for try await value in group { seen.append(value) }
                return seen
            }

            #expect(try await store.state(for: run.id).findingCount == 50)
            // Each call saw a distinct count: no two updates read the same state.
            #expect(Set(results) == Set(1...50))
        }
    }

    @Test func updateKeepsUnrelatedFieldsAndNeverLowersRevision() async throws {
        try await withTempDir { dir in
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            let stale = try await store.createRun(copying: try makeSource(in: dir), durationSeconds: 60)
            #expect(try await store.beginRevision(for: stale.id, config: GeminiRunConfig()) == 1)

            // A change closure that tries to roll the revision back is not obeyed.
            let updated = try await store.update(stale.id) {
                $0.stage = .uploaded
                $0.revision = 0
            }
            #expect(updated.revision == 1)
            #expect(updated.stage == .uploaded)
            #expect(try await store.state(for: stale.id) == updated)

            // A stale whole-state save still never lowers the revision.
            try await store.save(stale)
            #expect(try await store.state(for: stale.id).revision == 1)
        }
    }

    @Test func updateOfMissingRunThrows() async throws {
        try await withTempDir { dir in
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            let missing = UUID()
            await #expect(throws: InspectionStoreError.runNotFound(missing)) {
                _ = try await store.update(missing) { $0.stage = .failed }
            }
        }
    }

    @Test func staleStateSaveNeverRollsRevisionBack() async throws {
        try await withTempDir { dir in
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            let stale = try await store.createRun(copying: try makeSource(in: dir), durationSeconds: 60)

            #expect(try await store.beginRevision(for: stale.id, config: GeminiRunConfig()) == 1)
            let firstConfig = try #require(try await store.read(.config(1), run: stale.id))

            // The caller kept its pre-bump copy (revision 0) and saves it later.
            var older = stale
            older.stage = .uploaded
            try await store.save(older)
            let reloaded = try await store.state(for: stale.id)
            #expect(reloaded.revision == 1)
            #expect(reloaded.stage == .uploaded)

            var other = GeminiRunConfig()
            other.fps = 2.0
            #expect(try await store.beginRevision(for: stale.id, config: other) == 2)
            #expect(try await store.read(.config(1), run: stale.id) == firstConfig)
            #expect(try await store.state(for: stale.id).revision == 2)
        }
    }

    @Test func beginRevisionSkipsFoldersAheadOfState() async throws {
        try await withTempDir { dir in
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            let run = try await store.createRun(copying: try makeSource(in: dir), durationSeconds: 60)
            #expect(try await store.beginRevision(for: run.id, config: GeminiRunConfig()) == 1)

            // state.revision is 1, but r5/ already exists on disk.
            let runFolder = store.url(for: .compressed, run: run.id).deletingLastPathComponent()
            let r5 = runFolder.appendingPathComponent("r5", isDirectory: true)
            try FileManager.default.createDirectory(at: r5, withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: r5.appendingPathComponent("pass1.json"))
            // Names that are not revision folders are ignored.
            try FileManager.default.createDirectory(at: runFolder.appendingPathComponent("rx"), withIntermediateDirectories: true)

            #expect(try await store.beginRevision(for: run.id, config: GeminiRunConfig()) == 6)
            #expect(try await store.state(for: run.id).revision == 6)
            #expect(try await store.read(.pass1(5), run: run.id) == Data("keep".utf8))
        }
    }

    @Test func findingFileNamesAreSafe() async throws {
        try await withTempDir { dir in
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            let run = try await store.createRun(copying: try makeSource(in: dir), durationSeconds: 5)
            let runFolder = store.url(for: .compressed, run: run.id).deletingLastPathComponent().standardizedFileURL

            let evil = store.url(for: .frame(1, "../evil"), run: run.id).standardizedFileURL
            #expect(evil.lastPathComponent == "f_evil.jpg")
            #expect(evil.path.hasPrefix(runFolder.path + "/"))
            #expect(evil.deletingLastPathComponent().lastPathComponent == "frames")

            for hostile in ["../../x", "/etc/passwd", "a/b", "..", ".", "", "f1/../../y"] {
                for file in [RunFile.frame(1, hostile), .pass2(1, hostile), .annotated(1, hostile), .original(hostile)] {
                    let url = store.url(for: file, run: run.id).standardizedFileURL
                    #expect(url.path.hasPrefix(runFolder.path + "/"), "\(file)")
                }
            }
            // Normal ids pass through unchanged.
            #expect(store.url(for: .frame(2, "f12"), run: run.id).lastPathComponent == "f12.jpg")
            #expect(store.url(for: .pass2(2, "f12"), run: run.id).lastPathComponent == "f12.json")
            #expect(store.url(for: .annotated(2, "f12"), run: run.id).lastPathComponent == "f12.jpg")

            // Writing through a hostile id lands inside the run folder.
            try await store.write(Data("x".utf8), .frame(1, "../evil"), run: run.id)
            #expect(try await store.read(.frame(1, "../evil"), run: run.id) == Data("x".utf8))
            #expect(!FileManager.default.fileExists(atPath: runFolder.deletingLastPathComponent().appendingPathComponent("evil.jpg").path))
        }
    }

    @Test func stateRoundTripsAndListsNewestFirst() async throws {
        try await withTempDir { dir in
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            let source = try makeSource(in: dir)
            var a = try await store.createRun(copying: source, durationSeconds: 10)
            var b = try await store.createRun(copying: source, durationSeconds: 20)
            var c = try await store.createRun(copying: source, durationSeconds: 30)
            a.createdAt = Date(timeIntervalSince1970: 1_000)
            b.createdAt = Date(timeIntervalSince1970: 3_000)
            c.createdAt = Date(timeIntervalSince1970: 2_000)
            b.findingCount = 4
            b.worstSeverity = .red
            b.stage = .failed
            b.failedStage = .uploading
            b.failureMessage = "offline"
            for run in [a, b, c] { try await store.save(run) }

            #expect(try await store.state(for: b.id) == b)
            let listed = try await store.listRuns()
            #expect(listed.map(\.id) == [b.id, c.id, a.id])
        }
    }

    @Test func listRunsOnMissingRootIsEmptyAndSkipsJunk() async throws {
        try await withTempDir { dir in
            let root = dir.appendingPathComponent("Inspections")
            let store = FileInspectionStore(root: root)
            #expect(try await store.listRuns().isEmpty)
            let run = try await store.createRun(copying: try makeSource(in: dir), durationSeconds: 5)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("not-a-run"), withIntermediateDirectories: true)
            #expect(try await store.listRuns().map(\.id) == [run.id])
        }
    }

    @Test func listRunsSweepsOnlyOldOrphanTempFiles() async throws {
        try await withTempDir { dir in
            let root = dir.appendingPathComponent("Inspections")
            let store = FileInspectionStore(root: root)
            let run = try await store.createRun(copying: try makeSource(in: dir), durationSeconds: 5)
            let revision = try await store.beginRevision(for: run.id, config: GeminiRunConfig())
            try await store.write(Data("c".utf8), .compressed, run: run.id)
            try await store.write(Data("{}".utf8), .pass1(revision), run: run.id)
            try await store.write(Data("{}".utf8), .report(revision), run: run.id)

            let folder = root.appendingPathComponent(run.id.uuidString)
            let revisionFolder = folder.appendingPathComponent("r\(revision)")
            let twoDaysAgo = Date().addingTimeInterval(-2 * 24 * 60 * 60)
            func plant(_ name: String, in parent: URL, old: Bool) throws -> URL {
                let url = parent.appendingPathComponent(name)
                try Data("junk".utf8).write(to: url)
                if old { try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: url.path) }
                return url
            }
            let uuid = UUID().uuidString
            let oldTemp = try plant(".state.json.\(uuid).tmp", in: folder, old: true)
            let oldNestedTemp = try plant(".pass1.json.\(UUID().uuidString).tmp", in: revisionFolder, old: true)
            let freshTemp = try plant(".state.json.\(UUID().uuidString).tmp", in: folder, old: false)
            // Decoys that look similar but are not the store's temp files, even though they are old.
            let decoys = [
                try plant("notes.tmp", in: folder, old: true),
                try plant(".hidden.tmp", in: folder, old: true),
                try plant("state.json.\(uuid).tmp", in: folder, old: true),
                try plant(".state.json.not-a-uuid.tmp", in: folder, old: true),
                try plant(".state.json.\(uuid)", in: folder, old: true),
            ]
            // Real files, aged past the cutoff, must survive too.
            let realFiles = ["state.json", "compressed.mp4", "original.mp4", "r\(revision)/pass1.json", "r\(revision)/report.json"]
            for name in realFiles {
                try FileManager.default.setAttributes(
                    [.modificationDate: twoDaysAgo], ofItemAtPath: folder.appendingPathComponent(name).path)
            }

            #expect(try await store.listRuns().map(\.id) == [run.id])

            let fm = FileManager.default
            #expect(!fm.fileExists(atPath: oldTemp.path))
            #expect(!fm.fileExists(atPath: oldNestedTemp.path))
            #expect(fm.fileExists(atPath: freshTemp.path))
            for decoy in decoys { #expect(fm.fileExists(atPath: decoy.path), "\(decoy.lastPathComponent)") }
            for name in realFiles { #expect(fm.fileExists(atPath: folder.appendingPathComponent(name).path), "\(name)") }
        }
    }

    @Test func stateForUnknownRunThrows() async throws {
        try await withTempDir { dir in
            let store = FileInspectionStore(root: dir.appendingPathComponent("Inspections"))
            await #expect(throws: (any Error).self) { _ = try await store.state(for: UUID()) }
        }
    }

    @Test func stateWithUploadRecordSurvivesReload() async throws {
        try await withTempDir { dir in
            let root = dir.appendingPathComponent("Inspections")
            let store = FileInspectionStore(root: root)
            var run = try await store.createRun(copying: try makeSource(in: dir), durationSeconds: 90)
            let uploadedAt = Date(timeIntervalSince1970: 1_800_000_000.25)
            run.stage = .uploading
            run.upload = UploadRecord(
                name: "files/abc123",
                uri: "https://generativelanguage.googleapis.com/v1beta/files/abc123",
                mimeType: "video/mp4",
                uploadedAt: uploadedAt,
                isActive: false
            )
            try await store.save(run)

            let reloaded = try await FileInspectionStore(root: root).state(for: run.id)
            #expect(reloaded == run)
            #expect(reloaded.upload?.name == "files/abc123")
            #expect(reloaded.upload?.uploadedAt == uploadedAt)
            #expect(reloaded.upload?.isActive == false)
            #expect(reloaded.schemaVersion == 1)
        }
    }

    @Test func runFileRelativePaths() {
        #expect(RunFile.compressed.relativePath == "compressed.mp4")
        #expect(RunFile.config(3).relativePath == "r3/config.json")
        #expect(RunFile.pass1(3).relativePath == "r3/pass1.json")
        #expect(RunFile.pass1Call(3).relativePath == "r3/pass1.call.json")
        #expect(RunFile.report(3).relativePath == "r3/report.json")
        #expect(RunFile.frame(3, "f1").relativePath == "r3/frames/f1.jpg")
        #expect(RunFile.pass2(3, "f1").relativePath == "r3/pass2/f1.json")
        #expect(RunFile.annotated(3, "f1").relativePath == "r3/annotated/f1.jpg")
    }

    @Test func inspectionReportRoundTrips() throws {
        let finding = Finding(
            id: "f1", component: "Front brake pads", severity: .red, category: .safety,
            timestampSeconds: 12.5, measuredValue: "2 mm", techTranscript: "t", customerSummary: "c", visualTargetHint: "h"
        )
        let report = InspectionReport(
            runID: UUID(), createdAt: Date(timeIntervalSince1970: 1_800_000_000), modelID: "m",
            findings: [ReportFinding(finding: finding, hasArrow: true)]
        )
        let data = try JSONEncoder().encode(report)
        let back = try JSONDecoder().decode(InspectionReport.self, from: data)
        #expect(back.schemaVersion == 1)
        #expect(back.runID == report.runID)
        #expect(back.findings == report.findings)
        #expect(back.modelID == "m")
    }
}
