import AVFoundation

/// Joins the stretches of one recording without re-encoding.
enum SegmentJoiner {
    enum Failure: Error { case nothingReadable, noExporter }

    private struct Stretch {
        let url: URL
        /// Held so its tracks stay readable: a track does not keep its asset alive.
        let asset: AVURLAsset
        let video: AVAssetTrack
        let audio: AVAssetTrack?
        let length: CMTime
        let transform: CGAffineTransform
    }

    /// One readable stretch is returned as it is. `skipped` counts stretches that could not be read.
    static func join(_ segments: [URL], to output: URL) async throws -> (url: URL, skipped: Int) {
        var stretches: [Stretch] = []
        for url in segments {
            if let stretch = try? await load(url) { stretches.append(stretch) }
        }
        let skipped = segments.count - stretches.count
        guard let first = stretches.first else { throw Failure.nothingReadable }
        if stretches.count == 1 { return (first.url, skipped) }

        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.noExporter }
        let audio = stretches.contains { $0.audio != nil }
            ? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            : nil
        // The composition does not take the source's rotation by itself.
        video.preferredTransform = first.transform

        var cursor = CMTime.zero
        for stretch in stretches {
            let range = CMTimeRange(start: .zero, duration: stretch.length)
            try video.insertTimeRange(range, of: stretch.video, at: cursor)
            if let source = stretch.audio { try audio?.insertTimeRange(range, of: source, at: cursor) }
            cursor = cursor + stretch.length
        }

        try? FileManager.default.removeItem(at: output)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
        else { throw Failure.noExporter }
        try await export.export(to: output, as: .mov)
        return (output, skipped)
    }

    private static func load(_ url: URL) async throws -> Stretch? {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        let (range, transform) = try await video.load(.timeRange, .preferredTransform)
        var length = range.duration
        // The shorter of the two, so the next stretch's sound starts with its picture.
        if let audio { length = min(length, try await audio.load(.timeRange).duration) }
        guard length > .zero else { return nil }
        return Stretch(url: url, asset: asset, video: video, audio: audio, length: length, transform: transform)
    }
}
