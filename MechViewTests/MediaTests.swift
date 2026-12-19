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
}
