import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import MechViewKit
import Testing
@testable import MechView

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

    @Test func sampleTimesAreDenseOnAShortClip() {
        // A 6 s clip is all "edge": every quarter second from the start to one frame before the end.
        let times = VideoVINFinder.sampleTimes(durationSeconds: 6, videoEnd: 6, frameInterval: 0.1)
        #expect(times.count == 24)
        #expect(times.first == 0)
        #expect(abs((times.last ?? 0) - 5.9) < 1e-9)
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func sampleTimesAreDensestAtTheStartAndEnd() {
        // The mechanic often shows the VIN plate right at the start or end; a plate in view for 1-2 s must not fall
        // between two samples. First and last 3 s: every 0.25 s. In between: every 0.5 s.
        let times = VideoVINFinder.sampleTimes(durationSeconds: 60, videoEnd: 60, frameInterval: 0.04)
        let last = 60 - 0.04
        let gaps = zip(times, times.dropFirst()).map { (at: $0, gap: $1 - $0) }
        for g in gaps where g.at < 2.99 || g.at >= last - 3 {
            #expect(g.gap <= 0.25 + 1e-9, "gap \(g.gap) at \(g.at)")
        }
        for g in gaps where g.at >= 3 && g.at < last - 3 - 0.5 {
            #expect(abs(g.gap - 0.5) < 1e-9, "gap \(g.gap) at \(g.at)")
        }
        #expect(times.first == 0)
        #expect(abs((times.last ?? 0) - last) < 1e-9)
        #expect(times.count <= VideoVINFinder.maxFrames)
    }

    @Test func aLongClipKeepsItsDenseEdgesWhenTheMiddleIsStretched() {
        let times = VideoVINFinder.sampleTimes(durationSeconds: 3600, videoEnd: 3600, frameInterval: 1.0 / 30)
        #expect(times.prefix(12).elementsEqual((0..<12).map { Double($0) * 0.25 }))
        let last = 3600 - 1.0 / 30
        #expect(times.suffix(12).allSatisfy { $0 >= last - 3 - 1e-9 })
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
        #expect(times.count == 15)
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
        let reader = FakeVINReader { index in index == 8 ? Self.text(Self.honda) : [] }
        let result = try await Self.find(url, reader: reader)
        #expect(result.map(\.vin) == [Self.honda])
        #expect(result.first?.tier == .textValid)
        guard case .video(let seconds)? = result.first?.source else {
            Issue.record("expected a video source")
            return
        }
        #expect(abs(seconds - 2) < 0.01)
        // One sighting never stops the search.
        #expect(reader.callCount == 24)
    }

    @Test func progressIsMonotonicAndEndsAtTheTotal() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let log = ProgressLog()
        _ = try await Self.find(url, reader: FakeVINReader(), log: log)
        let values = log.values
        #expect(!values.isEmpty)
        #expect(values.allSatisfy { $0.total == 24 })
        #expect(zip(values, values.dropFirst()).allSatisfy { $0.done <= $1.done })
        #expect(values.first?.done == 0)  // "0 of 24" is reported before the first frame is read
        #expect(values.last?.done == 24)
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
        #expect(log.values.last?.total == 24)
    }

    @Test func repeatedSwapCandidatesNeverStopTheSearch() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader { _ in Self.text(Self.hondaSwapped) }
        let result = try await Self.find(url, reader: reader)
        #expect(reader.callCount == 24)
        #expect(result.first?.tier == .textValidAfterOneSwap)
        #expect(result.first?.vin == Self.honda)
    }

    @Test func repeatedMismatchCandidatesNeverStopTheSearch() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader { _ in Self.text("VIN " + Self.mismatch) }
        let result = try await Self.find(url, reader: reader)
        #expect(reader.callCount == 24)
        #expect(result.first?.tier == .checksumMismatchNearVIN)
    }

    @Test func noVINGivesAnEmptyResultAfterReadingEveryFrame() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader()
        let result = try await Self.find(url, reader: reader)
        #expect(result.isEmpty)
        #expect(reader.callCount == 24)
    }

    @Test func cancellationMidRunThrowsAndStopsReading() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = FakeVINReader(hook: { index in
            // The second frame never finishes by itself: only cancellation ends it.
            if index == 1 { try await Task.sleep(for: .seconds(60)) }
        })
        let task = Task { try await Self.find(url, reader: reader) }
        let deadline = ContinuousClock.now + .seconds(30)
        while reader.callCount < 2 {
            guard ContinuousClock.now < deadline else {
                task.cancel()
                Issue.record("the second frame was never read")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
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

    @Test func cancellationIsCheckedBetweenFramesEvenIfTheReaderReturnsNormally() async throws {
        let url = try await Self.plainClip()
        defer { try? FileManager.default.removeItem(at: url) }
        // The reader cancels its own task while reading frame 2 (index 1) and then returns normally.
        let reader = FakeVINReader(hook: { index in
            if index == 1 { withUnsafeCurrentTask { $0?.cancel() } }
        })
        let task = Task { try await Self.find(url, reader: reader) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(reader.callCount == 2)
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
        #expect(log.values.isEmpty)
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
        let image = VisionVINReaderTests.blankImage()
        let reader = FakeVINReader { index in index == 1 ? Self.text(Self.honda) : [] }
        let log = ProgressLog()
        let result = try await VideoVINFinder(reader: reader).scan(
            total: 3, progress: { done, total in log.record(done, total) }
        ) { index in
            // Frame 1 fails to decode; the reported time is whatever the decoder says (2.4, not a whole second).
            index == 1 ? .failed : .decoded(image, seconds: index == 0 ? 0 : 2.4)
        }
        // The failed frame is not read, but it still counts toward progress.
        #expect(reader.callCount == 2)
        #expect(result.map(\.vin) == [Self.honda])
        #expect(result.first?.source == .video(seconds: 2.4))
        #expect(log.values.map(\.done) == [0, 1, 2, 3])
    }

    // MARK: - Real Vision on a generated clip

    @Test func findsAVINDrawnIntoSomeFramesOfARealClip() async throws {
        // 6 s clip; the VIN is on screen from 2 s to 4 s only.
        let url = try await Self.vinClip(Self.honda, seconds: 6, visible: 2..<4)
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try await Self.find(url, duration: 6, reader: VisionVINReader())
        #expect(result.first?.vin == Self.honda)
        guard case .video(let seconds)? = result.first?.source else {
            Issue.record("expected a video source")
            return
        }
        // First seen in a frame inside the window, never before it.
        #expect(seconds >= 1.99 && seconds < 4)
    }

    /// A 1920x1080 clip, 5 frames per second, showing `vin` in large black text on white (in every frame, or only
    /// while the time is inside `visible`; the other frames are plain white).
    static func vinClip(_ vin: String, seconds: Double, visible: Range<Double>? = nil) async throws -> URL {
        let width = 1920, height = 1080, fps = 5
        func buffer(showing lines: [String]) throws -> CVPixelBuffer {
            let picture = VisionVINReaderTests.textImage(lines, size: CGSize(width: width, height: height))
            var created: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &created)
            let buffer = try #require(created)
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            guard let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { throw TestClipError.pixelBuffer }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return buffer
        }
        let withVIN = try buffer(showing: [vin])
        let blank = try buffer(showing: [])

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
            let showsVIN = visible?.contains(Double(index) / Double(fps)) ?? true
            guard adaptor.append(showsVIN ? withVIN : blank, withPresentationTime: time) else {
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

extension VideoVINFinderTests {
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
}
