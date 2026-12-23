import AVFoundation
import Foundation
import Testing
@testable import MechView

private func folder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("bay-\(UUID().uuidString)", isDirectory: true)
}

private func clip(seconds: Double, audio: Double? = nil) async throws -> URL {
    var spec = ClipSpec(width: 320, height: 240, rotation: 90, seconds: seconds)
    spec.audioSeconds = audio
    return try await TestClips.make(spec)
}

struct PendingRecordingStoreTests {
    @Test func listsASegmentBeforeItIsWrittenAndIgnoresEmptyOnes() throws {
        let store = PendingRecordingStore(directory: folder())
        defer { store.discard() }
        #expect(!store.hasRecording)
        let began = Date(timeIntervalSince1970: 100)
        let first = try store.newSegmentURL(now: began)
        #expect(!store.hasRecording, "Nothing written yet")
        try Data([1, 2, 3]).write(to: first)
        let second = try store.newSegmentURL(now: Date(timeIntervalSince1970: 200))
        try Data().write(to: second)
        #expect(store.segments.map(\.lastPathComponent) == [first.lastPathComponent])
        #expect(store.startedAt == began)
        #expect(store.hasRecording)
    }

    @Test func discardRemovesEverything() throws {
        let store = PendingRecordingStore(directory: folder())
        try Data([1]).write(to: try store.newSegmentURL(now: Date()))
        store.discard()
        #expect(!store.hasRecording)
        #expect(store.segments.isEmpty)
        #expect(store.startedAt == nil)
    }
}

@Suite(.timeLimit(.minutes(2)))
struct SegmentJoinerTests {
    private func output() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("join-\(UUID().uuidString).mov")
    }

    private func seconds(_ url: URL) async throws -> Double {
        try await AVURLAsset(url: url).load(.duration).seconds
    }

    @Test func joinsPortraitStretchesKeepingThemUpright() async throws {
        let a = try await clip(seconds: 1, audio: 1), b = try await clip(seconds: 2, audio: 2)
        let joined = try await SegmentJoiner.join([a, b], to: output())
        #expect(joined.skipped == 0)
        #expect(abs(try await seconds(joined.url) - 3) < 0.2)
        let asset = AVURLAsset(url: joined.url)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let transform = try await video.load(.preferredTransform)
        #expect(transform.b == 1 && transform.c == -1, "Still portrait")
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
    }

    @Test func oneStretchIsUsedAsItIs() async throws {
        let a = try await clip(seconds: 1)
        let joined = try await SegmentJoiner.join([a], to: output())
        #expect(joined.url == a)
    }

    @Test func longerAudioIsTrimmedSoSoundDoesNotDrift() async throws {
        let a = try await clip(seconds: 1, audio: 2), b = try await clip(seconds: 1, audio: 1)
        let joined = try await SegmentJoiner.join([a, b], to: output())
        #expect(abs(try await seconds(joined.url) - 2) < 0.2)
    }

    @Test func anUnreadableStretchIsSkipped() async throws {
        let bad = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID().uuidString).mov")
        try Data([0, 1, 2]).write(to: bad)
        let a = try await clip(seconds: 1), b = try await clip(seconds: 1)
        let joined = try await SegmentJoiner.join([a, bad, b], to: output())
        #expect(joined.skipped == 1)
        await #expect(throws: (any Error).self) { try await SegmentJoiner.join([bad], to: self.output()) }
    }
}
