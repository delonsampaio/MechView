import Foundation

/// The walkaround being recorded, on disk until its run exists. Each stretch between pauses is its own file,
/// listed in the manifest before it is written, so a killed app loses at most the last fragment.
struct PendingRecordingStore: Sendable {
    let directory: URL

    private struct Manifest: Codable {
        var startedAt: Date
        var segments: [String]
    }

    private var manifestURL: URL { directory.appendingPathComponent("manifest.json") }

    /// Where the stretches are joined on Done.
    var joinedURL: URL { directory.appendingPathComponent("joined.mov") }

    private var manifest: Manifest? {
        guard let data = try? Data(contentsOf: manifestURL) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }

    var startedAt: Date? { manifest?.startedAt }

    /// The stretches that hold something, in the order they were filmed.
    var segments: [URL] {
        (manifest?.segments ?? []).compactMap { name in
            let url = directory.appendingPathComponent(name)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            return (size ?? 0) > 0 ? url : nil
        }
    }

    var hasRecording: Bool { !segments.isEmpty }

    /// Lists the next stretch and returns where to write it.
    func newSegmentURL(now: Date) throws -> URL {
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)

        var updated = manifest ?? Manifest(startedAt: now, segments: [])
        let name = "segment-\(updated.segments.count + 1)-\(UUID().uuidString.prefix(8)).mov"
        updated.segments.append(name)
        try JSONEncoder().encode(updated).write(to: manifestURL, options: .atomic)
        return directory.appendingPathComponent(name)
    }

    func discard() {
        try? FileManager.default.removeItem(at: directory)
    }
}
