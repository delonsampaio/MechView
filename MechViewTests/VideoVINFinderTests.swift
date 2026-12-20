import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import MechViewKit
import Testing
@testable import MechView

/// A scripted `VINReading`: records every call and returns what the script says for that call index.
/// Recognised text is never printed.
final class FakeVINReader: VINReading, @unchecked Sendable {
    struct Call: Sendable {
        let width: Int
        let height: Int
        let orientation: CGImagePropertyOrientation
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var firstFrame: CGImage?
    private let script: @Sendable (Int) -> [RecognizedItem]
    private let hook: (@Sendable (Int) async throws -> Void)?

    init(
        script: @escaping @Sendable (Int) -> [RecognizedItem] = { _ in [] },
        hook: (@Sendable (Int) async throws -> Void)? = nil
    ) {
        self.script = script
        self.hook = hook
    }

    var calls: [Call] { lock.withLock { recorded } }
    var callCount: Int { lock.withLock { recorded.count } }
    var firstImage: CGImage? { lock.withLock { firstFrame } }

    func readItems(in image: CGImage, orientation: CGImagePropertyOrientation) async throws -> [RecognizedItem] {
        let index = lock.withLock { () -> Int in
            recorded.append(Call(width: image.width, height: image.height, orientation: orientation))
            if firstFrame == nil { firstFrame = image }
            return recorded.count - 1
        }
        try await hook?(index)
        return script(index)
    }
}

/// Collects `(done, total)` progress reports.
final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(done: Int, total: Int)] = []

    func record(_ done: Int, _ total: Int) { lock.withLock { entries.append((done, total)) } }
    var values: [(done: Int, total: Int)] { lock.withLock { entries } }
}

@Suite(.serialized)
struct VideoVINFinderTests {
    static let honda = "1HGCM82633A004352"
    /// One legal-character swap (B for 8) away from `honda`.
    static let hondaSwapped = "1HGCMB2633A004352"
    /// Same shape as `honda` with a wrong check digit.
    static let mismatch = "1HGCM826" + "4" + "3A004352"

    static func text(_ string: String) -> [RecognizedItem] {
        [RecognizedItem(kind: .text, text: string, confidence: 0.9, lineIndex: 0)]
    }

    static func barcode(_ string: String) -> [RecognizedItem] {
        [RecognizedItem(kind: .barcode, text: string, confidence: nil, lineIndex: nil)]
    }

    /// A plain clip with one frame per second of display time: `seconds` long, times 0...(seconds-1).
    static func plainClip(seconds: Double = 6, rotation: Int = 0) async throws -> URL {
        try await TestClips.make(ClipSpec(
            width: 640, height: 360, rotation: rotation, seconds: seconds, framesPerSecond: 10))
    }

    static func find(
        _ url: URL, duration: Double = 6, reader: any VINReading, log: ProgressLog = ProgressLog()
    ) async throws -> [VINCandidate] {
        try await VideoVINFinder(reader: reader).find(in: url, durationSeconds: duration) { done, total in
            log.record(done, total)
        }
    }

    // MARK: - Sample times (pure)

    @Test func sampleTimesAreOnePerSecondOnAShortClip() {
        let times = VideoVINFinder.sampleTimes(durationSeconds: 6, videoEnd: 6, frameInterval: 0.1)
        #expect(times == [0, 1, 2, 3, 4, 5])
    }

    @Test func sampleTimesNeverExceedTheCap() {
        let times = VideoVINFinder.sampleTimes(durationSeconds: 3600, videoEnd: 3600, frameInterval: 1.0 / 30)
        #expect(times.count == 240)
        #expect(times.count <= VideoVINFinder.maxFrames)
        #expect(times.first == 0)
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
        #expect((times.last ?? 0) <= 3600 - 1.0 / 30 + 1e-9)
        for duration in [239.0, 240, 241, 242, 479, 480, 500, 100_000] {
            let count = VideoVINFinder.sampleTimes(durationSeconds: duration, videoEnd: duration, frameInterval: 0.04).count
            #expect(count <= 240, "duration \(duration) gave \(count)")
        }
    }

    @Test func sampleTimesStayBeforeTheVideoTrackEnd() {
        // The container runs longer than the video track (audio outlasts it): stop one frame before the track end.
        let times = VideoVINFinder.sampleTimes(durationSeconds: 10, videoEnd: 4, frameInterval: 0.5)
        #expect(times == [0, 1, 2, 3])
        #expect((times.last ?? 0) <= 4 - 0.5)
    }

    @Test func sampleTimesHandleDegenerateInput() {
        #expect(VideoVINFinder.sampleTimes(durationSeconds: 0, videoEnd: 0, frameInterval: 0.1).isEmpty)
        #expect(VideoVINFinder.sampleTimes(durationSeconds: -3, videoEnd: nil, frameInterval: 0.1).isEmpty)
        #expect(VideoVINFinder.sampleTimes(durationSeconds: .nan, videoEnd: nil, frameInterval: 0.1).isEmpty)
        #expect(VideoVINFinder.sampleTimes(durationSeconds: .infinity, videoEnd: nil, frameInterval: 0.1).isEmpty)
        // A clip shorter than one frame interval still gets its first frame.
        #expect(VideoVINFinder.sampleTimes(durationSeconds: 0.05, videoEnd: 0.05, frameInterval: 0.1) == [0])
    }

    // MARK: - Real clip, fake reader

    @Test func findsTheVINAndReportsTheFrameTime() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader { index in index == 2 ? Self.text(Self.honda) : [] }
        let result = try await Self.find(url, reader: reader)
        #expect(result.map(\.vin) == [Self.honda])
        #expect(result.first?.tier == .textValid)
        guard case .video(let seconds)? = result.first?.source else {
            Issue.record("expected a video source")
            return
        }
        #expect(abs(seconds - 2) < 0.01)
        // One sighting never stops the search.
        #expect(reader.callCount == 6)
    }

    @Test func progressIsMonotonicAndEndsAtTheTotal() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let log = ProgressLog()
        _ = try await Self.find(url, reader: FakeVINReader(), log: log)
        let values = log.values
        #expect(!values.isEmpty)
        #expect(values.allSatisfy { $0.total == 6 })
        #expect(zip(values, values.dropFirst()).allSatisfy { $0.done <= $1.done })
        #expect(values.last?.done == 6)
    }

    @Test func aBarcodeHitStopsTheSearch() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader { index in index == 1 ? Self.barcode(Self.honda) : [] }
        let log = ProgressLog()
        let result = try await Self.find(url, reader: reader, log: log)
        #expect(reader.callCount == 2)
        #expect(result.first?.tier == .barcodeValid)
        #expect(result.first?.vin == Self.honda)
        #expect(log.values.last?.done == 2)
    }

    @Test func theSameTextValidVINInTwoFramesStopsTheSearch() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader { index in index == 1 || index == 3 ? Self.text(Self.honda) : [] }
        let log = ProgressLog()
        let result = try await Self.find(url, reader: reader, log: log)
        #expect(reader.callCount == 4)
        #expect(result.first?.vin == Self.honda)
        #expect(result.first?.seenInFrames == 2)
        #expect(log.values.last?.done == 4)
        #expect(log.values.last?.total == 6)
    }

    @Test func repeatedSwapCandidatesNeverStopTheSearch() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader { _ in Self.text(Self.hondaSwapped) }
        let result = try await Self.find(url, reader: reader)
        #expect(reader.callCount == 6)
        #expect(result.first?.tier == .textValidAfterOneSwap)
        #expect(result.first?.vin == Self.honda)
    }

    @Test func repeatedMismatchCandidatesNeverStopTheSearch() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader { _ in Self.text("VIN " + Self.mismatch) }
        let result = try await Self.find(url, reader: reader)
        #expect(reader.callCount == 6)
        #expect(result.first?.tier == .checksumMismatchNearVIN)
    }

    @Test func noVINGivesAnEmptyResultAfterReadingEveryFrame() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader()
        let result = try await Self.find(url, reader: reader)
        #expect(result.isEmpty)
        #expect(reader.callCount == 6)
    }

    @Test func cancellationMidRunThrowsAndStopsReading() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader(hook: { index in
            // The second frame never finishes by itself: only cancellation ends it.
            if index == 1 { try await Task.sleep(for: .seconds(60)) }
        })
        let task = Task { try await Self.find(url, reader: reader) }
        while reader.callCount < 2 { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await Task.sleep(for: .milliseconds(200))
        #expect(reader.callCount == 2)
    }

    @Test func cancellationBetweenFramesStopsBeforeTheNextRead() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Self.find(url, reader: reader)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(reader.callCount == 0)
    }

    // MARK: - Odd inputs

    @Test func zeroDurationReturnsEmptyWithoutReading() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader()
        let log = ProgressLog()
        let result = try await Self.find(url, duration: 0, reader: reader, log: log)
        #expect(result.isEmpty)
        #expect(reader.callCount == 0)
    }

    @Test func aMissingFileThrows() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).mp4")
        let reader = FakeVINReader()
        await #expect(throws: (any Error).self) { _ = try await Self.find(url, reader: reader) }
        #expect(reader.callCount == 0)
    }

    @Test func aFileWithNoVideoTrackThrowsNoVideoTrack() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("audio-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 1,
            ])
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
            buffer.frameLength = 44_100
            try file.write(from: buffer)
        }
        let reader = FakeVINReader()
        await #expect(throws: MediaError.noVideoTrack) { _ = try await Self.find(url, duration: 1, reader: reader) }
        #expect(reader.callCount == 0)
    }

    @Test(arguments: [90, 270])
    func aRotatedClipIsReadUpright(rotation: Int) async throws {
        let spec = ClipSpec(width: 640, height: 360, rotation: rotation, seconds: 2, framesPerSecond: 10)
        let url = try await TestClips.make(spec)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader()
        _ = try await Self.find(url, duration: 2, reader: reader)
        let first = try #require(reader.calls.first)
        // Stored landscape, displayed portrait: the frame already carries the rotation.
        #expect(first.width == 360 && first.height == 640)
        #expect(reader.calls.allSatisfy { $0.orientation == .up })
        let image = try #require(reader.firstImage)
        #expect(try DecodedImage(cgImage: image).quadrantColours == spec.expectedDisplayColours)
    }

    // MARK: - Failed frames (seam)

    @Test func aFrameThatFailsToDecodeIsSkipped() async throws {
        let image = try #require(VisionVINReaderTests.blankImage())
        let reader = FakeVINReader { index in index == 1 ? Self.text(Self.honda) : [] }
        let log = ProgressLog()
        let frames = AsyncStream<VideoVINFinder.FrameOutcome> { continuation in
            continuation.yield(.decoded(image, seconds: 0))
            continuation.yield(.failed)
            continuation.yield(.decoded(image, seconds: 2))
            continuation.finish()
        }
        let result = try await VideoVINFinder(reader: reader).scan(frames: frames, total: 3) { done, total in
            log.record(done, total)
        }
        // The failed frame is not read, but it still counts toward progress.
        #expect(reader.callCount == 2)
        #expect(result.map(\.vin) == [Self.honda])
        #expect(log.values.map(\.done) == [1, 2, 3])
    }

    // MARK: - Real Vision on a generated clip

    @Test func findsAVINDrawnIntoARealClip() async throws {
        let url = try await Self.vinClip(Self.honda, seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try await Self.find(url, duration: 3, reader: VisionVINReader())
        #expect(result.first?.vin == Self.honda)
        guard case .video? = result.first?.source else {
            Issue.record("expected a video source")
            return
        }
    }

    /// A 1920x1080 clip, 5 frames per second, showing `vin` in large black text on white in every frame.
    static func vinClip(_ vin: String, seconds: Double) async throws -> URL {
        let width = 1920, height = 1080, fps = 5
        let picture = VisionVINReaderTests.textImage([vin], size: CGSize(width: width, height: height))
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &created)
        let buffer = try #require(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard context != nil else { throw TestClipError.pixelBuffer }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vin-clip-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else {
            throw TestClipError.writerFailed(writer.error?.localizedDescription ?? "startWriting")
        }
        writer.startSession(atSourceTime: .zero)
        for index in 0..<Int(seconds * Double(fps)) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let time = CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw TestClipError.writerFailed(writer.error?.localizedDescription ?? "append")
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw TestClipError.writerFailed(writer.error?.localizedDescription ?? "finishWriting")
        }
        return url
    }
}
