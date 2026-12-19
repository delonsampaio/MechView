import Foundation

/// File-system `InspectionStore`: `<root>/<uuid>/` per run. Every write goes to a
/// temp file in the same directory and is then renamed over the destination.
public actor FileInspectionStore: InspectionStore {
    private let root: URL
    /// Test seam: runs after the temp file is written and before it replaces the
    /// destination. A throw here simulates a failure mid-write.
    private let afterTempWrite: @Sendable (URL) throws -> Void

    public init(root: URL) {
        self.root = root
        self.afterTempWrite = { _ in }
    }

    init(root: URL, afterTempWrite: @escaping @Sendable (URL) throws -> Void) {
        self.root = root
        self.afterTempWrite = afterTempWrite
    }

    public nonisolated func url(for file: RunFile, run: UUID) -> URL {
        runFolder(run).appendingPathComponent(file.relativePath, isDirectory: false)
    }

    public func createRun(copying source: URL, durationSeconds: Double) async throws -> RunState {
        let id = UUID()
        let ext = source.pathExtension
        let originalName = ext.isEmpty ? "original" : "original.\(ext)"
        let folder = runFolder(id)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try atomicWrite(to: folder.appendingPathComponent(RunFile.safeFileName(originalName))) { temp in
                try FileManager.default.copyItem(at: source, to: temp)
            }
            let state = RunState(
                id: id,
                createdAt: Date(),
                originalFileName: originalName,
                durationSeconds: durationSeconds,
                stage: .saved
            )
            try saveState(state)
            return state
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    public func state(for run: UUID) async throws -> RunState {
        try loadState(run)
    }

    public func save(_ state: RunState) async throws {
        try saveState(state)
    }

    /// Read, change and write with no suspension point in between (the body is synchronous,
    /// so the actor cannot be re-entered).
    @discardableResult
    public func update(_ run: UUID, _ change: @Sendable (inout RunState) -> Void) async throws -> RunState {
        var state = try loadState(run)
        change(&state)
        // `change` may not roll the revision back or move the run to another id.
        state.id = run
        try saveState(state)
        return try loadState(run)
    }

    public func write(_ data: Data, _ file: RunFile, run: UUID) async throws {
        try writeData(data, to: url(for: file, run: run))
    }

    public func read(_ file: RunFile, run: UUID) async throws -> Data? {
        let url = url(for: file, run: run)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    public func removeDerivedFiles(revision: Int, run: UUID) async throws {
        let folder = url(for: .config(revision), run: run).deletingLastPathComponent()
        for name in ["pass2", "frames", "annotated", "report.json", "pass1.call.json"] {
            let target = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
        }
    }

    public func listRuns() async throws -> [RunState] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return []
        }
        var runs: [RunState] = []
        for entry in entries {
            guard let id = UUID(uuidString: entry.lastPathComponent) else { continue }
            sweepOrphanTempFiles(in: entry)
            guard let state = try? loadState(id) else { continue }
            runs.append(state)
        }
        return runs.sorted { $0.createdAt > $1.createdAt }
    }

    public func beginRevision(for run: UUID, config: GeminiRunConfig) async throws -> Int {
        var state = try loadState(run)
        let next = max(state.revision, highestRevisionFolder(run)) + 1
        try writeData(Self.encoder.encode(config), to: url(for: .config(next), run: run))
        state.revision = next
        try saveState(state)
        return next
    }

    // MARK: - Internals

    private nonisolated func runFolder(_ run: UUID) -> URL {
        root.appendingPathComponent(run.uuidString, isDirectory: true)
    }

    private func stateURL(_ run: UUID) -> URL {
        runFolder(run).appendingPathComponent("state.json", isDirectory: false)
    }

    private func loadState(_ run: UUID) throws -> RunState {
        guard let data = try? Data(contentsOf: stateURL(run)) else {
            throw InspectionStoreError.runNotFound(run)
        }
        return try Self.decoder.decode(RunState.self, from: data)
    }

    /// Never lowers `revision`: a caller holding a pre-bump copy of the state must
    /// not be able to roll the revision counter back onto an existing `r<N>/` folder.
    private func saveState(_ state: RunState) throws {
        var state = state
        if let stored = try? loadState(state.id), stored.revision > state.revision {
            state.revision = stored.revision
        }
        try writeData(Self.encoder.encode(state), to: stateURL(state.id))
    }

    /// How long a temp file may sit before it counts as left over by an interrupted write.
    private static let orphanAge: TimeInterval = 24 * 60 * 60

    /// `.<destination name>.<UUID>.tmp`, the name `atomicWrite` gives its temp files.
    private static let tempFileName = try! NSRegularExpression(
        pattern: #"^\..+\.[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\.tmp$"#)

    static func isTempFileName(_ name: String) -> Bool {
        tempFileName.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    /// Deletes temp files an interrupted atomic write left in a run folder (any depth) once they are
    /// more than a day old. Only regular files whose names match the store's own temp pattern are
    /// touched: the original, `compressed.mp4`, `state.json` and the report files never match it.
    private func sweepOrphanTempFiles(in runFolder: URL, now: Date = Date()) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: runFolder, includingPropertiesForKeys: keys) else { return }
        var stale: [URL] = []
        for case let url as URL in walker where Self.isTempFileName(url.lastPathComponent) {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) > Self.orphanAge else { continue }
            stale.append(url)
        }
        for url in stale { try? FileManager.default.removeItem(at: url) }
    }

    /// Highest N among existing `r<N>` folders in the run folder (0 if none).
    private func highestRevisionFolder(_ run: UUID) -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: runFolder(run).path)) ?? []
        return names.compactMap { name -> Int? in
            guard name.hasPrefix("r"), name.count > 1, name.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(name.dropFirst())
        }.max() ?? 0
    }

    private func writeData(_ data: Data, to destination: URL) throws {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try atomicWrite(to: destination) { try data.write(to: $0) }
    }

    /// Fills a temp file next to `destination`, then replaces the destination with it.
    /// On any failure the temp file is removed and the old content stays.
    private func atomicWrite(to destination: URL, fill: (URL) throws -> Void) throws {
        let temp = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try fill(temp)
            try afterTempWrite(temp)
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    // Dates use the default `.deferredToDate` (reference-date double): an exact round trip.
    // `.secondsSince1970` re-bases the double and can lose the last bits of `Date()`.
    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        return d
    }
}
