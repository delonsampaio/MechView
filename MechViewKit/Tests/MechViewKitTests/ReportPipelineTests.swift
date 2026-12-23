import Foundation
import Testing
@testable import MechViewKit

// MARK: - Fakes

/// One-shot signal a test can wait on.
private actor Latch {
    private var fired = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func fire() {
        fired = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }

    func wait() async {
        if fired { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

/// Shared counters and switches for the fake client and compressor.
private actor Script {
    private(set) var uploads = 0
    private(set) var compressions = 0
    private(set) var pass1Calls = 0
    private(set) var pass2Calls = 0
    var uploadError: Error?
    var pass1Error: Error?
    var failPass2 = false
    var blockPass1 = false
    var blockCompress = false
    var blockPass2 = false
    /// Frame timestamps whose Pass 2 call fails with an HTTP error.
    var failPass2At: Set<Double> = []
    /// Hold the first compression until `releaseCompress` fires (a run that is provably in flight).
    var holdFirstCompress = false
    /// Hold the Pass 1 call with this 1-based number until `releaseHeldPass1` fires.
    var holdPass1Call: Int?
    var pass1Reply: String
    /// Frame timestamps for which Pass 2 locates the part.
    var locatedAt: Set<Double> = [5, 10]
    let reachedPass1 = Latch()
    let reachedCompress = Latch()
    let reachedPass2 = Latch()
    let reachedHeldCompress = Latch()
    let releaseCompress = Latch()
    let reachedHeldPass1 = Latch()
    let releaseHeldPass1 = Latch()

    init(pass1Reply: String) { self.pass1Reply = pass1Reply }

    func noteUpload() throws {
        if let uploadError { throw uploadError }
        uploads += 1
    }
    /// The 1-based number of this compression.
    func noteCompression() -> Int { compressions += 1; return compressions }
    /// The 1-based number of this Pass 1 call.
    func notePass1() -> Int { pass1Calls += 1; return pass1Calls }
    func notePass2() { pass2Calls += 1 }

    func set(uploadError: Error?) { self.uploadError = uploadError }
    func set(pass1Error: Error?) { self.pass1Error = pass1Error }
    func set(failPass2: Bool) { self.failPass2 = failPass2 }
    func set(blockPass1: Bool) { self.blockPass1 = blockPass1 }
    func set(blockCompress: Bool) { self.blockCompress = blockCompress }
    func set(blockPass2: Bool) { self.blockPass2 = blockPass2 }
    func set(failPass2At: Set<Double>) { self.failPass2At = failPass2At }
    func set(holdFirstCompress: Bool) { self.holdFirstCompress = holdFirstCompress }
    func set(holdPass1Call: Int?) { self.holdPass1Call = holdPass1Call }
}

private struct FakeClient: GeminiClient {
    let script: Script

    func uploadFile(at: URL, mimeType: String, displayName: String) async throws -> GeminiFile {
        // Yield a few times so two concurrent starts would interleave if both ran.
        for _ in 0..<5 { await Task.yield() }
        try await script.noteUpload()
        return GeminiFile(name: "files/abc", uri: "https://example.test/files/abc", mimeType: "video/mp4", state: .processing)
    }

    func file(named name: String) async throws -> GeminiFile {
        GeminiFile(name: name, uri: "https://example.test/files/abc", mimeType: "video/mp4", state: .active)
    }

    func generate(model: String, body: Data) async throws -> GeminiResponse {
        let isPass2 = String(decoding: body, as: UTF8.self).contains("inlineData")
        let text: String
        if isPass2 {
            await script.notePass2()
            let timestamp = Self.frameTimestamp(in: body)
            if await script.blockPass2 {
                await script.reachedPass2.fire()
                try await Task.sleep(for: .seconds(3600)) // ended by cancellation
            }
            let failsHere = await script.failPass2At.contains(timestamp)
            if await script.failPass2 || failsHere { throw GeminiError.http(500, "boom") }
            let located = await script.locatedAt.contains(timestamp)
            text = located ? #"{"found":true,"box_2d":[100,200,300,400],"label":"part"}"# : #"{"found":false,"box_2d":null}"#
        } else {
            let call = await script.notePass1()
            if await script.holdPass1Call == call {
                await script.reachedHeldPass1.fire()
                await script.releaseHeldPass1.wait()
            }
            if await script.blockPass1 {
                await script.reachedPass1.fire()
                try await Task.sleep(for: .seconds(3600)) // ended by cancellation
            }
            if let error = await script.pass1Error { throw error }
            text = await script.pass1Reply
        }
        let log = CallLog(method: "POST", path: "/test", redactedHeaders: [:], requestBody: body, statusCode: 200, durationSeconds: 0)
        return GeminiResponse(text: text, rawJSON: Data(), log: log)
    }

    func listModels() async throws -> [String] { [] }

    /// The timestamp encoded in the `frame@<t>` JPEG a Pass 2 body carries.
    static func frameTimestamp(in body: Data) -> Double {
        guard
            let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            let contents = root["contents"] as? [[String: Any]],
            let parts = contents.first?["parts"] as? [[String: Any]],
            let inline = parts.compactMap({ $0["inlineData"] as? [String: Any] }).first,
            let b64 = inline["data"] as? String,
            let data = Data(base64Encoded: b64),
            let text = String(data: data, encoding: .utf8),
            let t = Double(text.dropFirst("frame@".count))
        else { return -999 }
        return t
    }
}

private struct FakeCompressor: VideoCompressing {
    let script: Script

    func compress(original: URL, to: URL) async throws {
        let number = await script.noteCompression()
        if number == 1, await script.holdFirstCompress {
            await script.reachedHeldCompress.fire()
            await script.releaseCompress.wait()
        }
        if await script.blockCompress {
            await script.reachedCompress.fire()
            try await Task.sleep(for: .seconds(3600)) // ended by cancellation
        }
        for _ in 0..<5 { await Task.yield() }
        try Data("compressed".utf8).write(to: to)
    }
}

private struct FakeFrames: FrameProviding {
    let durationSeconds: Double = 30
    func jpegFrame(atSeconds t: Double) async throws -> Data { Data("frame@\(t)".utf8) }
}

private struct FakeFrameFactory: FrameSourceFactory {
    func frames(for originalURL: URL) async throws -> FrameProviding { FakeFrames() }
}

private actor MarkingAnnotator: Annotating {
    struct Call: Equatable { var frame: Data; var box: NormalizedBox?; var severity: Severity }
    private(set) var calls: [Call] = []

    func annotate(frameJPEG: Data, box: NormalizedBox?, severity: Severity) async throws -> Data {
        calls.append(Call(frame: frameJPEG, box: box, severity: severity))
        guard box != nil else { return frameJPEG }
        return frameJPEG + Data("|arrow".utf8)
    }
}

// MARK: - Fixture

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func raw(_ severity: String, _ category: String, t: Double) -> String {
    """
    {"id":"x","component":"part-\(severity)","severity":"\(severity)","category":"\(category)",\
    "timestamp_seconds":\(t),"tech_transcript":"tt","customer_summary":"cs","visual_target_hint":"vh"}
    """
}

/// Red@5 (f1), yellow@10 (f2), green@20 (f3). Pass 2 locates f1 and f2, not f3.
private let threeFindings = #"{"findings":[\#(raw("green", "maintenance", t: 20)),\#(raw("red", "safety", t: 5)),\#(raw("yellow", "reliability", t: 10))]}"#

private struct Fixture {
    let store: FileInspectionStore
    let script: Script
    let annotator = MarkingAnnotator()
    let run: UUID

    init(pass1Reply: String = threeFindings) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MechViewPipelineTests-\(UUID().uuidString)")
        store = FileInspectionStore(root: root)
        script = Script(pass1Reply: pass1Reply)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("src-\(UUID().uuidString).mov")
        try Data([1, 2, 3]).write(to: source)
        run = try await store.createRun(copying: source, durationSeconds: 30).id
    }

    /// A new pipeline over the same store and fakes (a "relaunched app").
    func pipeline() -> ReportPipeline {
        let service = GeminiVideoService(client: FakeClient(script: script), store: store, now: { t0 }, sleep: { _ in })
        return ReportPipeline(
            store: store, service: service, compressor: FakeCompressor(script: script),
            frameFactory: FakeFrameFactory(), annotator: annotator, now: { t0 })
    }

    func state() async throws -> RunState { try await store.state(for: run) }

    func exists(_ file: RunFile) -> Bool {
        FileManager.default.fileExists(atPath: store.url(for: file, run: run).path)
    }
}

/// Collects every state a stream yields until the run reaches a resting stage.
private func collect(_ stream: AsyncStream<RunState>) -> Task<[RunState], Never> {
    Task {
        var seen: [RunState] = []
        for await state in stream {
            seen.append(state)
            if state.stage == .rendered || state.stage == .failed { break }
        }
        return seen
    }
}

private func orderedStages(_ states: [RunState]) -> [RunStage] {
    var stages: [RunStage] = []
    for state in states where stages.last != state.stage { stages.append(state.stage) }
    return stages
}

// MARK: - Tests

@Suite struct ReportPipelineTests {
    @Test func happyPathReachesRenderedAndWritesAnnotatedFiles() async throws {
        let f = try await Fixture()
        let pipeline = f.pipeline()
        let collector = collect(await pipeline.updates())

        await pipeline.start(run: f.run, config: GeminiRunConfig())

        #expect(orderedStages(await collector.value) == [.compressed, .uploading, .uploaded, .pass1Done, .pass2Done, .rendered])

        let state = try await f.state()
        #expect(state.stage == .rendered)
        #expect(state.revision == 1)
        #expect(state.failedStage == nil)
        #expect(state.findingCount == 3)
        #expect(state.worstSeverity == .red)
        #expect(f.exists(.compressed))
        #expect(f.exists(.report(1)))

        let report = try await pipeline.report(for: f.run)
        #expect(report.runID == f.run)
        #expect(report.createdAt == t0)
        #expect(report.modelID == GeminiRunConfig().modelID)
        // Red, yellow, green; Pass 2 located f1 and f2 but not f3.
        #expect(report.findings.map(\.finding.id) == ["f1", "f2", "f3"])
        #expect(report.findings.map(\.finding.severity) == [.red, .yellow, .green])
        #expect(report.findings.map(\.hasArrow) == [true, true, false])

        // Annotation ran on the stored used-frame JPEG and wrote r1/annotated/<id>.jpg.
        for id in ["f1", "f2", "f3"] {
            let stored = try #require(try await f.store.read(.frame(1, id), run: f.run))
            let annotated = try #require(try await f.store.read(.annotated(1, id), run: f.run))
            let call = try #require(await f.annotator.calls.first { $0.frame == stored })
            #expect(annotated == (call.box == nil ? stored : stored + Data("|arrow".utf8)))
        }
        let calls = await f.annotator.calls
        #expect(calls.count == 3)
        #expect(calls.filter { $0.box != nil }.count == 2)
        #expect(await f.script.uploads == 1)
    }

    @Test func resumesFromLastFinishedStage() async throws {
        let f = try await Fixture()
        await f.script.set(blockPass1: true)
        let first = f.pipeline()
        let running = Task { await first.start(run: f.run, config: GeminiRunConfig()) }
        await f.script.reachedPass1.wait()
        running.cancel()
        await running.value

        let paused = try await f.state()
        #expect(paused.stage == .uploaded)
        #expect(paused.upload?.isActive == true)
        #expect(await f.script.uploads == 1)

        // A new pipeline instance continues at Pass 1 and does not upload or compress again.
        await f.script.set(blockPass1: false)
        let second = f.pipeline()
        await second.start(run: f.run, config: GeminiRunConfig())

        let done = try await f.state()
        #expect(done.stage == .rendered)
        #expect(await f.script.uploads == 1)
        #expect(await f.script.compressions == 1)
        #expect(await f.script.pass1Calls == 2)
    }

    @Test func cancelledStartLeavesResumableStateNotFailed() async throws {
        let f = try await Fixture()
        await f.script.set(blockCompress: true)
        let pipeline = f.pipeline()
        let running = Task { await pipeline.start(run: f.run, config: GeminiRunConfig()) }
        await f.script.reachedCompress.wait()
        running.cancel()
        await running.value

        let state = try await f.state()
        #expect(state.stage == .saved)
        #expect(state.failedStage == nil)
        #expect(state.failureMessage == nil)

        await f.script.set(blockCompress: false)
        await f.pipeline().start(run: f.run, config: GeminiRunConfig())
        #expect(try await f.state().stage == .rendered)
    }

    @Test func offlineAtStartKeepsOriginalAndFailsAtUpload() async throws {
        let f = try await Fixture()
        await f.script.set(uploadError: URLError(.notConnectedToInternet))
        let pipeline = f.pipeline()

        await pipeline.start(run: f.run, config: GeminiRunConfig())

        let failed = try await f.state()
        #expect(failed.stage == .failed)
        #expect(failed.failedStage == .uploading)
        let message = try #require(failed.failureMessage)
        #expect(!message.isEmpty)
        #expect(message.lowercased().contains("connect") || message.lowercased().contains("internet"))
        let original = f.store.url(for: .original(failed.originalFileName), run: f.run)
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(f.exists(.compressed))

        // Back online: start again resumes at the upload, without compressing a second time.
        await f.script.set(uploadError: nil)
        await pipeline.start(run: f.run, config: GeminiRunConfig())
        let done = try await f.state()
        #expect(done.stage == .rendered)
        #expect(done.failedStage == nil)
        #expect(done.failureMessage == nil)
        #expect(await f.script.compressions == 1)
        #expect(await f.script.uploads == 1)
    }

    @Test func quotaErrorBecomesReadableFailure() async throws {
        let f = try await Fixture()
        await f.script.set(pass1Error: GeminiError.quotaExhausted)

        await f.pipeline().start(run: f.run, config: GeminiRunConfig()) // does not throw

        let state = try await f.state()
        #expect(state.stage == .failed)
        #expect(state.failedStage == .pass1Done)
        let message = try #require(state.failureMessage).lowercased()
        #expect(message.contains("wait"))
        #expect(message.contains("busy"))
        // The upload survived, so a retry only repeats Pass 1.
        #expect(state.upload?.isActive == true)
    }

    @Test func rejectedUploadedFileFailsRunClearsRecordAndRetryUploadsAgain() async throws {
        let f = try await Fixture()
        await f.script.set(pass1Error: GeminiError.fileUnavailable(403, "File files/abc does not exist or no permission"))

        await f.pipeline().start(run: f.run, config: GeminiRunConfig())

        let failed = try await f.state()
        #expect(failed.stage == .failed)
        #expect(failed.failedStage == .pass1Done)
        #expect(failed.failureMessage == "Couldn't finish the report right now. Check your connection and try again.")
        #expect(failed.upload == nil)

        await f.script.set(pass1Error: nil)
        await f.pipeline().start(run: f.run, config: GeminiRunConfig())
        #expect(try await f.state().stage == .rendered)
        #expect(await f.script.uploads == 2)
        #expect(await f.script.compressions == 1)
    }

    @Test func secondStartWhileRunningIsIgnored() async throws {
        let f = try await Fixture()
        await f.script.set(holdFirstCompress: true)
        let pipeline = f.pipeline()

        let first = Task { await pipeline.start(run: f.run, config: GeminiRunConfig()) }
        // The first start is provably in flight: it sits inside the compressor.
        await f.script.reachedHeldCompress.wait()
        await pipeline.start(run: f.run, config: GeminiRunConfig())
        #expect(await f.script.compressions == 1)
        await f.script.releaseCompress.fire()
        await first.value

        #expect(await f.script.uploads == 1)
        #expect(await f.script.compressions == 1)
        #expect(await f.script.pass1Calls == 1)
        #expect(try await f.state().stage == .rendered)
        #expect(try await f.state().revision == 1)
    }

    @Test func rerunPass1WhileStartRunsIsIgnored() async throws {
        let f = try await Fixture()
        await f.script.set(holdFirstCompress: true)
        let pipeline = f.pipeline()

        let first = Task { await pipeline.start(run: f.run, config: GeminiRunConfig()) }
        await f.script.reachedHeldCompress.wait()
        await pipeline.rerunPass1(run: f.run, config: GeminiRunConfig())
        await f.script.releaseCompress.fire()
        await first.value

        let state = try await f.state()
        #expect(state.stage == .rendered)
        #expect(state.revision == 1)
        #expect(!f.exists(.config(2)))
        #expect(await f.script.pass1Calls == 1)
        #expect(await f.script.uploads == 1)
    }

    @Test func startWhileRerunPass1RunsIsIgnored() async throws {
        let f = try await Fixture()
        let pipeline = f.pipeline()
        await pipeline.start(run: f.run, config: GeminiRunConfig())
        #expect(await f.script.pass1Calls == 1)

        // The rerun's Pass 1 is call number 2; hold it.
        await f.script.set(holdPass1Call: 2)
        let rerun = Task { await pipeline.rerunPass1(run: f.run, config: GeminiRunConfig()) }
        await f.script.reachedHeldPass1.wait()
        // The run is mid-revision (stage reset below `.pass1Done`), so a start that was not
        // ignored would run Pass 1 again.
        await pipeline.start(run: f.run, config: GeminiRunConfig())
        #expect(await f.script.pass1Calls == 2)
        await f.script.releaseHeldPass1.fire()
        await rerun.value

        let state = try await f.state()
        #expect(state.stage == .rendered)
        #expect(state.revision == 2)
        #expect(await f.script.pass1Calls == 2)
        #expect(await f.script.uploads == 1)
    }

    @Test func cancelledPass2LeavesResumableStateNotFailed() async throws {
        let f = try await Fixture()
        await f.script.set(blockPass2: true)
        let pipeline = f.pipeline()
        let running = Task { await pipeline.start(run: f.run, config: GeminiRunConfig()) }
        await f.script.reachedPass2.wait()
        running.cancel()
        await running.value

        let paused = try await f.state()
        #expect(paused.stage == .pass1Done)
        #expect(paused.failedStage == nil)
        #expect(paused.failureMessage == nil)
        #expect(f.exists(.pass1(1)))

        // Resume repeats Pass 2 only.
        await f.script.set(blockPass2: false)
        await f.pipeline().start(run: f.run, config: GeminiRunConfig())
        #expect(try await f.state().stage == .rendered)
        #expect(await f.script.pass1Calls == 1)
        #expect(await f.script.uploads == 1)
    }

    @Test func cancelledRerunPass1LeavesResumableStateNotFailed() async throws {
        let f = try await Fixture()
        let pipeline = f.pipeline()
        await pipeline.start(run: f.run, config: GeminiRunConfig())
        let firstReport = try #require(try await f.store.read(.report(1), run: f.run))

        await f.script.set(blockPass1: true)
        let rerun = Task { await pipeline.rerunPass1(run: f.run, config: GeminiRunConfig()) }
        await f.script.reachedPass1.wait()
        rerun.cancel()
        await rerun.value

        let paused = try await f.state()
        #expect(paused.stage == .uploaded)
        #expect(paused.failedStage == nil)
        #expect(paused.failureMessage == nil)
        #expect(paused.revision == 2)
        #expect(paused.upload?.isActive == true)
        // The finished revision is untouched.
        #expect(try await f.store.read(.report(1), run: f.run) == firstReport)

        // A plain start resumes revision 2 at Pass 1, without uploading or compressing again.
        await f.script.set(blockPass1: false)
        await f.pipeline().start(run: f.run, config: GeminiRunConfig())
        let done = try await f.state()
        #expect(done.stage == .rendered)
        #expect(done.revision == 2)
        #expect(f.exists(.report(2)))
        #expect(await f.script.uploads == 1)
        #expect(await f.script.compressions == 1)
        #expect(await f.script.pass1Calls == 3)
    }

    @Test func rerunPass1MakesNewRevisionRendersAndReusesUpload() async throws {
        let f = try await Fixture()
        let pipeline = f.pipeline()
        await pipeline.start(run: f.run, config: GeminiRunConfig())
        let firstReport = try #require(try await f.store.read(.report(1), run: f.run))
        let firstFrame = try #require(try await f.store.read(.frame(1, "f1"), run: f.run))

        await pipeline.rerunPass1(run: f.run, config: GeminiRunConfig())

        let state = try await f.state()
        #expect(state.revision == 2)
        #expect(state.stage == .rendered)
        #expect(f.exists(.report(2)))
        #expect(f.exists(.config(2)))
        #expect(f.exists(.annotated(2, "f1")))
        // The first revision is untouched.
        #expect(try await f.store.read(.report(1), run: f.run) == firstReport)
        #expect(try await f.store.read(.frame(1, "f1"), run: f.run) == firstFrame)
        #expect(f.exists(.pass1(1)))
        #expect(await f.script.uploads == 1)
        #expect(await f.script.compressions == 1)
        #expect(await f.script.pass1Calls == 2)
        #expect(try await pipeline.report(for: f.run).findings.count == 3)
    }

    @Test func emptyFindingsRendersEmptyReport() async throws {
        let f = try await Fixture(pass1Reply: #"{"findings":[]}"#)
        let pipeline = f.pipeline()

        await pipeline.start(run: f.run, config: GeminiRunConfig())

        let state = try await f.state()
        #expect(state.stage == .rendered)
        #expect(state.findingCount == 0)
        #expect(state.worstSeverity == nil)
        #expect(f.exists(.report(1)))
        #expect(try await pipeline.report(for: f.run).findings.isEmpty)
        #expect(await f.annotator.calls.isEmpty)
    }

    @Test func unexpectedErrorsGetAPlainStepMessageWithANextStep() {
        struct Odd: Error {}
        let expected: [(RunStage, String)] = [
            (.compressed, "Preparing the video failed. Try again."),
            (.uploading, "Uploading the video failed. Try again."),
            (.pass1Done, "Reading the findings failed. Try again."),
            (.pass2Done, "Locating parts failed. Try again."),
            (.uploaded, "Building the report failed. Try again."),
        ]
        for (stage, text) in expected {
            #expect(ReportPipeline.message(for: Odd(), stage: stage) == text)
            #expect(!text.lowercased().contains("defect"))
        }
    }

    @Test func findingWithPass2ErrorStillReportedWithoutArrowThenRetries() async throws {
        let f = try await Fixture()
        // Only the yellow finding (f2, t = 10) fails. f1 locates at once; f3 tries t, t+1, t-1.
        await f.script.set(failPass2At: [10])
        let pipeline = f.pipeline()

        await pipeline.start(run: f.run, config: GeminiRunConfig())

        let state = try await f.state()
        #expect(state.stage == .failed)
        #expect(state.failedStage == .pass2Done)
        #expect(state.failureMessage?.isEmpty == false)
        let partial = try await pipeline.report(for: f.run)
        #expect(partial.findings.count == 3)
        #expect(partial.findings.map(\.hasArrow) == [true, false, false])
        let callsAfterFirstRun = await f.script.pass2Calls
        #expect(callsAfterFirstRun == 1 + 1 + 3)

        // Retry repeats only Pass 2 (the Pass 1 file is valid), and only for the errored finding.
        await f.script.set(failPass2At: [])
        await pipeline.start(run: f.run, config: GeminiRunConfig())
        let done = try await f.state()
        #expect(done.stage == .rendered)
        #expect(try await pipeline.report(for: f.run).findings.map(\.hasArrow) == [true, true, false])
        #expect(await f.script.pass1Calls == 1)
        #expect(await f.script.pass2Calls == callsAfterFirstRun + 1)
    }

    @Test func aRetryKeepsTheEditedCountAndColour() async throws {
        let f = try await Fixture()
        await f.script.set(failPass2At: [10])
        let pipeline = f.pipeline()
        await pipeline.start(run: f.run, config: GeminiRunConfig())
        // The only red finding becomes green and the green one is removed.
        try await f.store.saveEdits(
            ReportEdits(updatedAt: t0, overrides: [
                FindingOverride(findingID: "f1", severity: .green),
                FindingOverride(findingID: "f3", removed: true),
            ]), revision: 1, run: f.run)

        await f.script.set(failPass2At: [])
        await pipeline.start(run: f.run, config: GeminiRunConfig())

        let state = try await f.state()
        #expect(state.stage == .rendered)
        #expect(state.findingCount == 2)
        #expect(state.worstSeverity == .yellow)
    }

    @Test func twoSubscribersBothReceiveUpdates() async throws {
        let f = try await Fixture()
        let pipeline = f.pipeline()
        let expected: [RunStage] = [.compressed, .uploading, .uploaded, .pass1Done, .pass2Done, .rendered]

        let a = collect(await pipeline.updates())
        let b = collect(await pipeline.updates())
        // A third subscriber stops after its first state; the others must not notice.
        let quitter = await pipeline.updates()
        let quit = Task { () -> RunStage? in
            for await state in quitter { return state.stage }
            return nil
        }

        await pipeline.start(run: f.run, config: GeminiRunConfig())

        #expect(orderedStages(await a.value) == expected)
        #expect(orderedStages(await b.value) == expected)
        #expect(await quit.value == .compressed)
    }
}
