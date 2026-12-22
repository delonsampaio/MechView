import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import MechView

/// Media services run against synthetic clips written with `AVAssetWriter`.
/// Serialised so only one encode/export runs at a time on the simulator.
@Suite(.serialized)
struct MediaTests {
    static let rotationCases: [ClipSpec] = [
        ClipSpec(width: 1080, height: 1920, rotation: 0),
        ClipSpec(width: 1080, height: 1920, rotation: 90),
        ClipSpec(width: 1080, height: 1920, rotation: 180),
        ClipSpec(width: 1080, height: 1920, rotation: 270),
        // How an iPhone stores a portrait take: landscape pixels plus a quarter-turn transform.
        ClipSpec(width: 1920, height: 1080, rotation: 90),
        ClipSpec(width: 1920, height: 1080, rotation: 270),
        ClipSpec(width: 1920, height: 1080, rotation: 0),
    ]

    private static func displaySize(of url: URL) async throws -> CGSize {
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let display = natural.applying(transform)
        return CGSize(width: abs(display.width).rounded(), height: abs(display.height).rounded())
    }

    private func frame(of url: URL, at seconds: Double) async throws -> DecodedImage {
        let source = try await FrameExtractorFactory().frames(for: url)
        return try DecodedImage(jpeg: try await source.jpegFrame(atSeconds: seconds))
    }

    @Test(arguments: rotationCases)
    func exportedPortraitClipDisplaysUpright(spec: ClipSpec) async throws {
        try await assertExportIsUpright(spec, compressor: VideoCompressor())
    }

    /// The composition fallback (used only if the preset gets orientation wrong) must be right on its own.
    @Test(arguments: rotationCases)
    func compositionFallbackDisplaysUpright(spec: ClipSpec) async throws {
        try await assertExportIsUpright(spec, compressor: VideoCompressor(alwaysUseComposition: true))
    }

    @Test func nonSixteenByNineSourcesNeedOnlyOneExport() async throws {
        for spec in [ClipSpec(width: 1080, height: 1440, rotation: 0),    // 4:3 portrait
                     ClipSpec(width: 1440, height: 1080, rotation: 90),   // 4:3 stored landscape, shown portrait
                     ClipSpec(width: 1440, height: 1080, rotation: 0),    // 4:3 landscape
                     ClipSpec(width: 640, height: 480, rotation: 0)] {    // below 720p
            let source = try await TestClips.make(spec)
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: output) }

            let usedComposition = try await VideoCompressor().compressReportingComposition(original: source, to: output)

            let size = try await Self.displaySize(of: output)
            #expect(!usedComposition, "\(spec.testDescription)")
            #expect((size.height > size.width) == spec.displaysPortrait, "\(spec.testDescription) \(size)")
            #expect(max(size.width, size.height) <= 1280, "\(spec.testDescription) \(size)")
            // Aspect ratio kept: no letterboxing, no stretching.
            #expect(abs(size.width / size.height - spec.displaySize.width / spec.displaySize.height) < 0.01,
                    "\(spec.testDescription) \(size)")
            let image = try await frame(of: output, at: 0.5)
            #expect(image.quadrantColours == spec.expectedDisplayColours, "\(spec.testDescription)")
        }
    }

    @Test func failedExportLeavesNoFileAtDestination() async throws {
        let spec = ClipSpec(width: 1080, height: 1920, rotation: 0)
        let source = try await TestClips.make(spec)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: output) }

        // Fallback rendered at the wrong size: the post-export assertion fails after a file was written.
        let wrongSize = VideoCompressor(alwaysUseComposition: true, fallbackRenderSizeOverride: CGSize(width: 320, height: 240))
        await #expect(throws: MediaError.self) {
            try await wrongSize.compress(original: source, to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))

        // A source that cannot be read: a stale file at the destination must not survive either.
        let junk = FileManager.default.temporaryDirectory.appendingPathComponent("junk-\(UUID().uuidString).mp4")
        try Data("not a video".utf8).write(to: junk)
        try Data("stale".utf8).write(to: output)
        defer { try? FileManager.default.removeItem(at: junk) }
        await #expect(throws: (any Error).self) {
            try await VideoCompressor().compress(original: junk, to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    private func assertExportIsUpright(_ spec: ClipSpec, compressor: VideoCompressor) async throws {
        let source = try await TestClips.make(spec)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: output) }

        try await compressor.compress(original: source, to: output)

        #expect(try await Self.displaySize(of: output) == spec.expectedExportSize)
        // The picture itself must be upright, not just the reported size.
        let image = try await frame(of: output, at: 0.5)
        #expect(image.quadrantColours == spec.expectedDisplayColours)
        let aspect = Double(image.width) / Double(image.height)
        #expect(abs(aspect - spec.expectedExportSize.width / spec.expectedExportSize.height) < 0.02)
    }

    @Test func frameExtractorReturnsUprightFrame() async throws {
        for spec in [ClipSpec(width: 1080, height: 1920, rotation: 0),
                     ClipSpec(width: 1080, height: 1920, rotation: 90),
                     ClipSpec(width: 1920, height: 1080, rotation: 90),
                     ClipSpec(width: 1920, height: 1080, rotation: 270)] {
            let clip = try await TestClips.make(spec)
            defer { try? FileManager.default.removeItem(at: clip) }
            let image = try await frame(of: clip, at: 0.5)
            #expect(image.quadrantColours == spec.expectedDisplayColours, "\(spec.testDescription)")
            // Downscaled to a 1600 px long edge, still in the displayed (upright) orientation.
            #expect((image.height > image.width) == spec.displaysPortrait, "\(spec.testDescription)")
            #expect(max(image.width, image.height) == 1600, "\(spec.testDescription)")
        }
    }

    @Test func frameExtractorUsesZeroTolerance() {
        let generator = FrameExtractor.makeGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: "/dev/null")))
        #expect(generator.requestedTimeToleranceBefore == .zero)
        #expect(generator.requestedTimeToleranceAfter == .zero)
        #expect(generator.appliesPreferredTrackTransform)
    }

    @Test func frameLongEdgeAtMost1600() async throws {
        let big = try await TestClips.make(ClipSpec(width: 3840, height: 2160, rotation: 0))
        let portrait = try await TestClips.make(ClipSpec(width: 1080, height: 1920, rotation: 0))
        defer { try? FileManager.default.removeItem(at: big); try? FileManager.default.removeItem(at: portrait) }

        let landscape = try await frame(of: big, at: 1.0)
        #expect(max(landscape.width, landscape.height) <= 1600)
        #expect(landscape.width == 1600 && abs(landscape.height - 900) <= 1)

        let tall = try await frame(of: portrait, at: 1.0)
        #expect(tall.height == 1600 && abs(tall.width - 900) <= 1)
    }

    @Test func frameAtOddTimesDoesNotThrow() async throws {
        let clip = try await TestClips.make(ClipSpec(width: 1080, height: 1920, rotation: 0, lateBottomRightWhite: true))
        defer { try? FileManager.default.removeItem(at: clip) }
        let source = try await FrameExtractorFactory().frames(for: clip)
        let duration = source.durationSeconds

        let negative = try DecodedImage(jpeg: try await source.jpegFrame(atSeconds: -1))
        let notANumber = try DecodedImage(jpeg: try await source.jpegFrame(atSeconds: .nan))
        let beyond = try DecodedImage(jpeg: try await source.jpegFrame(atSeconds: duration + 5))

        // First frame: bottom-right still yellow. Last frame: bottom-right has turned white.
        #expect(negative.quadrantColours[3] == .yellow)
        #expect(notANumber.quadrantColours[3] == .yellow)
        #expect(beyond.quadrantColours[3] == .white)
        #expect(beyond.quadrantColours[0] == .red)
    }

    @Test func frameAtEndOfContainerPastLastSampleDoesNotThrow() async throws {
        // The container runs 0.5 s past the last sample's presentation time, so no frame starts at `duration`.
        let spec = ClipSpec(width: 1080, height: 1920, rotation: 0, lateBottomRightWhite: true, containerExtraSeconds: 0.5)
        let clip = try await TestClips.make(spec)
        defer { try? FileManager.default.removeItem(at: clip) }
        let source = try await FrameExtractorFactory().frames(for: clip)
        #expect(source.durationSeconds > 2.4)

        for time in [source.durationSeconds, source.durationSeconds + 5, Double.infinity] {
            let image = try DecodedImage(jpeg: try await source.jpegFrame(atSeconds: time))
            #expect(image.quadrantColours[3] == .white, "t=\(time)")
            #expect(image.quadrantColours[0] == .red, "t=\(time)")
        }
    }

    @Test func frameAtEndWhenAudioOutlastsVideoDoesNotThrow() async throws {
        // The audio track runs 1 s past the last video frame, so the container is longer than the
        // video track and the last decodable time must come from the video track's own end.
        let spec = ClipSpec(width: 1080, height: 1920, rotation: 0, lateBottomRightWhite: true, audioSeconds: 3.0)
        let clip = try await TestClips.make(spec)
        defer { try? FileManager.default.removeItem(at: clip) }
        let asset = AVURLAsset(url: clip)
        let videoEnd = try await #require(asset.loadTracks(withMediaType: .video).first).load(.timeRange).end.seconds
        let containerEnd = try await asset.load(.duration).seconds
        #expect(containerEnd > videoEnd + 0.5, "the clip really has audio past the video (\(containerEnd) vs \(videoEnd))")

        let source = try await FrameExtractorFactory().frames(for: clip)
        for time in [videoEnd, containerEnd, containerEnd + 5, Double.infinity] {
            let image = try DecodedImage(jpeg: try await source.jpegFrame(atSeconds: time))
            #expect(image.quadrantColours[3] == .white, "t=\(time)")
            #expect(image.quadrantColours[0] == .red, "t=\(time)")
        }
    }

    @Test func clampedTimeKeepsRequestsInsideTheVideo() {
        let end = 10.0, interval = 0.1
        func clamp(_ t: Double, end: Double = end, interval: Double = interval) -> Double {
            FrameExtractor.clampedTime(seconds: t, end: end, frameInterval: interval)
        }
        for t in [Double.nan, -1, -Double.infinity, 0] { #expect(clamp(t) == 0, "t=\(t)") }
        for t in [end, end + 5, Double.infinity] { #expect(abs(clamp(t) - 9.9) < 1e-9, "t=\(t)") }
        #expect(clamp(4.25) == 4.25)
        #expect(abs(clamp(9.9) - 9.9) < 1e-9)
        // A clip shorter than one frame has nothing before its end to ask for.
        #expect(clamp(0.5, end: 0.05) == 0)
        #expect(clamp(0.5, end: 0) == 0)
        // A missing or broken frame interval falls back to 1/30.
        for bad: Double in [0, .nan, -1, .infinity] {
            #expect(abs(clamp(end, interval: bad) - (10 - 1.0 / 30)) < 1e-9, "interval=\(bad)")
        }
    }

    private struct ImageFailure: Error {}

    private final class ImageRequests: @unchecked Sendable {
        private let lock = NSLock()
        private var times: [Double] = []
        var seconds: [Double] { lock.withLock { times } }
        func record(_ time: CMTime) { lock.withLock { times.append(time.seconds) } }
    }

    private static func probe(
        at seconds: Double, failing: @escaping @Sendable (Int) -> Error?
    ) async -> (result: Result<Void, Error>, times: [Double]) {
        let requests = ImageRequests()
        let image = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        do {
            _ = try await FrameExtractor.image(atSeconds: seconds, end: 10, frameInterval: 0.1) { time in
                requests.record(time)
                if let error = failing(requests.seconds.count) { throw error }
                return image
            }
            return (.success(()), requests.seconds)
        } catch {
            return (.failure(error), requests.seconds)
        }
    }

    @Test func endOfClipFailureRetriesThreeFramesBeforeTheEnd() async throws {
        let (result, times) = await Self.probe(at: 99) { $0 == 1 ? ImageFailure() : nil }
        #expect(throws: Never.self) { try result.get() }
        #expect(times.count == 2)
        #expect(abs(times[0] - 9.9) < 0.002)
        #expect(abs(times[1] - 9.7) < 0.002)

        // The retry failing too surfaces its error.
        let (second, _) = await Self.probe(at: 99) { _ in ImageFailure() }
        #expect(throws: ImageFailure.self) { try second.get() }
    }

    @Test func midClipFailureIsNotRetriedAndCancellationNeverIs() async throws {
        let (mid, midTimes) = await Self.probe(at: 4) { _ in ImageFailure() }
        #expect(throws: ImageFailure.self) { try mid.get() }
        #expect(midTimes == [4])

        let (cancelled, cancelledTimes) = await Self.probe(at: 99) { _ in CancellationError() }
        #expect(throws: CancellationError.self) { try cancelled.get() }
        #expect(cancelledTimes.count == 1)
    }

    @Test func durationLoadsFromClip() async throws {
        let clip = try await TestClips.make(ClipSpec(width: 1080, height: 1920, rotation: 0))
        defer { try? FileManager.default.removeItem(at: clip) }

        let seconds = try await VideoFile.loadDuration(of: clip)
        #expect(abs(seconds - 2.0) < 0.1)
        #expect(abs(try await FrameExtractorFactory().frames(for: clip).durationSeconds - 2.0) < 0.1)
    }

    @Test func importCopyKeepsExtensionAndContent() throws {
        let original = FileManager.default.temporaryDirectory.appendingPathComponent("picked-\(UUID().uuidString).MOV")
        try Data("video bytes".utf8).write(to: original)
        defer { try? FileManager.default.removeItem(at: original) }

        let copy = try VideoFile.copyToTemporary(original)
        defer { try? FileManager.default.removeItem(at: copy.url) }

        #expect(copy.url != original)
        #expect(copy.url.pathExtension == "MOV")
        #expect(try Data(contentsOf: copy.url) == Data("video bytes".utf8))
    }

    @Test func staleSweepRemovesOnlyOldPickerCopies() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date()
        func make(_ name: String, age: TimeInterval) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data([1]).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
            return url
        }
        let day = 24.0 * 60 * 60
        let oldCopy = try make(VideoFile.temporaryPrefix + "A.mov", age: 2 * day)
        let freshCopy = try make(VideoFile.temporaryPrefix + "B.mov", age: 60)
        let oldOther = try make("someone-elses-file.mov", age: 30 * day)
        let oldPlain = try make(UUID().uuidString + ".mov", age: 30 * day)
        let subfolder = folder.appendingPathComponent(VideoFile.temporaryPrefix + "dir")
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-30 * day)], ofItemAtPath: subfolder.path)

        let removed = VideoFile.removeStaleTemporaryCopies(olderThan: day, in: folder, now: now)

        #expect(removed == 1)
        #expect(!FileManager.default.fileExists(atPath: oldCopy.path))
        #expect(FileManager.default.fileExists(atPath: freshCopy.path), "under a day old")
        #expect(FileManager.default.fileExists(atPath: oldOther.path), "not ours")
        #expect(FileManager.default.fileExists(atPath: oldPlain.path), "not ours")
        #expect(FileManager.default.fileExists(atPath: subfolder.path), "only regular files")

        // A new copy carries the prefix, so it is covered by the sweep later.
        let source = folder.appendingPathComponent("src.mov")
        try Data([2]).write(to: source)
        let copy = try VideoFile.copyToTemporary(source)
        defer { try? FileManager.default.removeItem(at: copy.url) }
        #expect(copy.url.lastPathComponent.hasPrefix(VideoFile.temporaryPrefix))
    }
}

/// The photo viewer's re-read of a moment at the video's own size.
@Suite(.serialized)
struct SharpFrameTests {
    @Test func aSharpFrameKeepsTheVideosFullSize() async throws {
        let clip = try await TestClips.make(ClipSpec(width: 1920, height: 1080, rotation: 0))
        defer { try? FileManager.default.removeItem(at: clip) }

        let sharp = try DecodedImage(jpeg: try await SharpFrameReader().sharpFrame(original: clip, atSeconds: 0.5))
        let stored = try await FrameExtractorFactory().frames(for: clip).jpegFrame(atSeconds: 0.5)

        #expect(sharp.width == 1920 && sharp.height == 1080)
        #expect(try DecodedImage(jpeg: stored).width == 1600)
    }

    @Test func aSharpFrameOfAPortraitClipIsUpright() async throws {
        let clip = try await TestClips.make(ClipSpec(width: 1920, height: 1080, rotation: 90))
        defer { try? FileManager.default.removeItem(at: clip) }

        let sharp = try DecodedImage(jpeg: try await SharpFrameReader().sharpFrame(original: clip, atSeconds: 0.5))

        #expect(sharp.width == 1080 && sharp.height == 1920)
    }
}
