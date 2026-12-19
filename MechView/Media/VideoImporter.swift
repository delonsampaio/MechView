import AVFoundation
import CoreTransferable
import UniformTypeIdentifiers

/// A video chosen in `PhotosPicker`, already copied to a file this app owns.
struct VideoFile: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            // The picker deletes its temp file when this closure returns, so copy now.
            try copyToTemporary(received.file)
        }
    }

    /// Every picker copy this app makes starts with this, so a sweep can tell them from other files.
    static let temporaryPrefix = "mechview-pick-"

    /// Copies `source` into a new unique temp URL, keeping the original extension.
    static func copyToTemporary(_ source: URL) throws -> VideoFile {
        let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(temporaryPrefix + UUID().uuidString)
            .appendingPathExtension(ext)
        try FileManager.default.copyItem(at: source, to: destination)
        return VideoFile(url: destination)
    }

    /// Deletes picker copies left in `directory` by an earlier launch (the app was killed while the
    /// long-video dialog was showing). Only regular files named with `temporaryPrefix` and last
    /// modified more than `age` seconds ago are touched. Returns how many were removed.
    @discardableResult
    static func removeStaleTemporaryCopies(
        olderThan age: TimeInterval = 24 * 60 * 60,
        in directory: URL = FileManager.default.temporaryDirectory,
        now: Date = Date()
    ) -> Int {
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return 0 }
        var removed = 0
        for file in files where file.lastPathComponent.hasPrefix(temporaryPrefix) {
            guard let values = try? file.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) > age else { continue }
            if (try? fileManager.removeItem(at: file)) != nil { removed += 1 }
        }
        return removed
    }

    /// Duration in seconds, used to fill `RunState.durationSeconds` and for `ImportPolicy.check`.
    static func loadDuration(of url: URL) async throws -> Double {
        let duration = try await AVURLAsset(url: url).load(.duration)
        let seconds = duration.seconds
        guard seconds.isFinite, seconds >= 0 else { throw MediaError.unreadableDuration }
        return seconds
    }
}
