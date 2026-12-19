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

    /// Copies `source` into a new unique temp URL, keeping the original extension.
    static func copyToTemporary(_ source: URL) throws -> VideoFile {
        let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
        try FileManager.default.copyItem(at: source, to: destination)
        return VideoFile(url: destination)
    }

    /// Duration in seconds, used to fill `RunState.durationSeconds` and for `ImportPolicy.check`.
    static func loadDuration(of url: URL) async throws -> Double {
        let duration = try await AVURLAsset(url: url).load(.duration)
        let seconds = duration.seconds
        guard seconds.isFinite, seconds >= 0 else { throw MediaError.unreadableDuration }
        return seconds
    }
}
