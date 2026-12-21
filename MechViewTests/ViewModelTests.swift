import Foundation
import MechViewKit
import Testing
@testable import MechView

// MARK: - Fakes

/// Scripted pipeline. `updates()` hands out one batch of states per call (then ends the stream),
/// or, after `sendAndFinish`, a stream that is already finished.
private actor FakePipeline: PipelineControlling {
    private(set) var startedRuns: [UUID] = []
    private(set) var startConfigs: [GeminiRunConfig] = []
    private(set) var rerunRuns: [UUID] = []
    private(set) var subscriptions = 0
    private var batches: [[RunState]]
    private var live: [AsyncStream<RunState>.Continuation] = []
    private var finished = false
    /// Streams stay open until `sendAndFinish` instead of ending after their scripted batch.
    private let keepsStreamsOpen: Bool
    var reportResult: Result<InspectionReport, any Error> = .failure(ReportPipelineError.reportNotFound(UUID()))

    init(batches: [[RunState]] = [], keepsStreamsOpen: Bool = false) {
        self.batches = batches
        self.keepsStreamsOpen = keepsStreamsOpen
    }

    func setReport(_ result: Result<InspectionReport, any Error>) {
        reportResult = result
    }

    func start(run: UUID, config: GeminiRunConfig) async {
        startedRuns.append(run)
        startConfigs.append(config)
    }

    func rerunPass1(run: UUID, config: GeminiRunConfig) async {
        rerunRuns.append(run)
    }

    func updates() async -> AsyncStream<RunState> {
        subscriptions += 1
        let (stream, continuation) = AsyncStream.makeStream(of: RunState.self, bufferingPolicy: .unbounded)
        if finished {
            continuation.finish()
            return stream
        }
        if !batches.isEmpty {
            for state in batches.removeFirst() { continuation.yield(state) }
        }
        if keepsStreamsOpen {
            live.append(continuation)
        } else {
            continuation.finish()
        }
        return stream
    }

    /// Delivers `state` to every stream that is subscribed right now, then ends them.
    /// A stream requested later gets nothing (the real pipeline never replays either).
    func sendAndFinish(_ state: RunState) {
        for continuation in live {
            continuation.yield(state)
            continuation.finish()
        }
        live = []
        finished = true
    }

    func report(for run: UUID) async throws -> InspectionReport {
        try reportResult.get()
    }
}

/// `start` blocks until released, so a test can look at the screen while a retry is under way.
private actor GatedPipeline: PipelineControlling {
    private var startCalled = false
    private var release: CheckedContinuation<Void, Never>?
    private var released = false

    func start(run: UUID, config: GeminiRunConfig) async {
        startCalled = true
        if released { return }
        await withCheckedContinuation { release = $0 }
    }

    /// Bounded like `waitUntil` (about two seconds): a start that never comes fails the test's own
    /// expectations instead of hanging the run.
    func waitUntilStartCalled() async {
        for _ in 0..<400 where !startCalled { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func releaseStart() {
        released = true
        release?.resume()
        release = nil
    }

    func rerunPass1(run: UUID, config: GeminiRunConfig) async {}
    func updates() async -> AsyncStream<RunState> {
        AsyncStream { $0.finish() }
    }
    func report(for run: UUID) async throws -> InspectionReport {
        throw ReportPipelineError.reportNotFound(run)
    }
}

/// `start` blocks until released and the update stream stays open, so a test can push the
/// updates a real pipeline would publish while it works.
private actor LivePipeline: PipelineControlling {
    private var live: [AsyncStream<RunState>.Continuation] = []
    private var startCalled = false
    private var release: CheckedContinuation<Void, Never>?
    private var released = false

    func start(run: UUID, config: GeminiRunConfig) async {
        startCalled = true
        if released { return }
        await withCheckedContinuation { release = $0 }
    }

    /// Bounded like `waitUntil` (about two seconds): a start that never comes fails the test's own
    /// expectations instead of hanging the run.
    func waitUntilStartCalled() async {
        for _ in 0..<400 where !startCalled { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func releaseStart() {
        released = true
        release?.resume()
        release = nil
    }

    func send(_ state: RunState) {
        for continuation in live { continuation.yield(state) }
    }

    func rerunPass1(run: UUID, config: GeminiRunConfig) async {}
    func updates() async -> AsyncStream<RunState> {
        let (stream, continuation) = AsyncStream.makeStream(of: RunState.self, bufferingPolicy: .unbounded)
        live.append(continuation)
        return stream
    }
    func report(for run: UUID) async throws -> InspectionReport {
        throw ReportPipelineError.reportNotFound(run)
    }
}

/// Holds the first caller until opened; later callers pass at once.
private actor FirstCallGate {
    private var calls = 0
    private var reached: [CheckedContinuation<Void, Never>] = []
    private var parked: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func pass() async {
        calls += 1
        guard calls == 1 else { return }
        for waiter in reached { waiter.resume() }
        reached = []
        if isOpen { return }
        await withCheckedContinuation { parked = $0 }
    }

    func waitUntilReached() async {
        if calls > 0 { return }
        await withCheckedContinuation { reached.append($0) }
    }

    func open() {
        isOpen = true
        parked?.resume()
        parked = nil
    }
}

/// A store whose `state(for:)` first runs a hook, then answers from the real store.
struct HookedStore: InspectionStore {
    let base: FileInspectionStore
    var beforeStateRead: @Sendable () async -> Void = {}
    /// Like `beforeStateRead`, told which run is being read.
    var beforeStateReadOf: @Sendable (UUID) async -> Void = { _ in }
    /// Runs after the real list was read and before it is returned: the result is already stale.
    var afterListRuns: @Sendable () async -> Void = {}
    /// When set, `listRuns` throws it.
    var listRunsError: (any Error)? = nil

    func createRun(copying source: URL, durationSeconds: Double) async throws -> RunState {
        try await base.createRun(copying: source, durationSeconds: durationSeconds)
    }
    func state(for run: UUID) async throws -> RunState {
        await beforeStateRead()
        await beforeStateReadOf(run)
        return try await base.state(for: run)
    }
    func save(_ state: RunState) async throws { try await base.save(state) }
    func update(_ run: UUID, _ change: @Sendable (inout RunState) -> Void) async throws -> RunState {
        try await base.update(run, change)
    }
    func write(_ data: Data, _ file: RunFile, run: UUID) async throws { try await base.write(data, file, run: run) }
    func read(_ file: RunFile, run: UUID) async throws -> Data? { try await base.read(file, run: run) }
    nonisolated func url(for file: RunFile, run: UUID) -> URL { base.url(for: file, run: run) }
    func listRuns() async throws -> [RunState] {
        if let listRunsError { throw listRunsError }
        let runs = try await base.listRuns()
        await afterListRuns()
        return runs
    }
    func removeDerivedFiles(revision: Int, run: UUID) async throws {
        try await base.removeDerivedFiles(revision: revision, run: run)
    }
    func beginRevision(for run: UUID, config: GeminiRunConfig) async throws -> Int {
        try await base.beginRevision(for: run, config: config)
    }
}

@MainActor
private final class FakeIdleTimer: IdleTimerControlling {
    private(set) var values: [Bool] = []
    var current: Bool { values.last ?? false }
    func setDisabled(_ disabled: Bool) { values.append(disabled) }
}

private struct FixedConfig: RunConfigProviding {
    func runConfig() -> GeminiRunConfig { GeminiRunConfig() }
}

// MARK: - Rig

/// A temp folder with a real store inside, plus helpers to create runs and source files.
private struct Rig {
    let folder: URL
    let store: FileInspectionStore

    init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("vm-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = FileInspectionStore(root: folder.appendingPathComponent("Inspections"))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    /// A small file standing in for the picker's temp copy.
    func makePickerCopy(bytes: Int = 2_000) throws -> URL {
        let url = folder.appendingPathComponent("picker-\(UUID().uuidString).mov")
        try Data(repeating: 7, count: bytes).write(to: url)
        return url
    }

    /// A run in the store, with `change` applied to its state.
    @discardableResult
    func makeRun(_ change: @Sendable (inout RunState) -> Void = { _ in }) async throws -> RunState {
        let source = try makePickerCopy()
        defer { try? FileManager.default.removeItem(at: source) }
        let created = try await store.createRun(copying: source, durationSeconds: 60)
        return try await store.update(created.id, change)
    }

    func writeReport(_ report: InspectionReport, revision: Int, run: UUID) async throws {
        try await store.write(try JSONEncoder().encode(report), .report(revision), run: run)
    }
}

private func finding(
    _ id: String,
    _ severity: Severity,
    component: String = "Brake pads",
    measured: String? = "3 mm",
    summary: String = "Front brake pads are thin.",
    transcript: String = "Front pads at three mil."
) -> Finding {
    Finding(
        id: id, component: component, severity: severity, category: .safety, timestampSeconds: 5,
        measuredValue: measured, techTranscript: transcript, customerSummary: summary, visualTargetHint: "pad")
}

private func report(_ run: UUID, _ findings: [ReportFinding]) -> InspectionReport {
    InspectionReport(runID: run, createdAt: Date(timeIntervalSince1970: 0), modelID: "test", findings: findings)
}

@MainActor
private func homeModel(
    _ rig: Rig,
    pipeline: FakePipeline = FakePipeline(),
    keyProblem: String? = nil,
    duration: Double = 30,
    freeBytes: Int64 = 10_000_000_000
) -> HomeViewModel {
    HomeViewModel(
        store: rig.store, pipeline: pipeline, configProvider: FixedConfig(), keyProblem: keyProblem,
        durationLoader: { _ in duration }, freeBytes: { freeBytes })
}

@MainActor
private func runModel(
    _ rig: Rig, run: UUID, pipeline: any PipelineControlling = FakePipeline(), idle: FakeIdleTimer = FakeIdleTimer()
) -> RunViewModel {
    RunViewModel(
        runID: run, store: rig.store, pipeline: pipeline, configProvider: FixedConfig(), idleTimer: idle)
}

/// Lets the main actor run until `condition` holds (at most about two seconds).
@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
}

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

// MARK: - Tests

@MainActor
struct ViewModelTests {
    // MARK: Report

    /// Review Focus 1: `{"findings": []}` must give a clear state, not a blank screen.
    @Test func emptyReportShowsNoFindingsState() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .rendered; $0.revision = 1 }
        let pipeline = FakePipeline()
        await pipeline.setReport(.success(report(state.id, [])))
        let model = ReportViewModel(runID: state.id, store: rig.store, pipeline: pipeline)

        await model.load()

        #expect(model.phase == .loaded)
        #expect(model.isEmpty)
        #expect(model.sections.isEmpty)
        #expect(model.emptyMessage == "No findings were recorded from this video. If you spoke findings, try a clearer recording.")
        #expect(model.counts.allSatisfy { $0.count == 0 })
    }

    @Test func droppedFindingsAreCountedFromPass1JSONAndNoted() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .rendered; $0.revision = 1 }
        let entries = [ReportFinding(finding: finding("f1", .red), hasArrow: true)]
        try await rig.writeReport(report(state.id, entries), revision: 1, run: state.id)
        // The raw reply is not valid JSON on purpose: only `dropped` may be read.
        let pass1 = #"{"rawResponse":"{ not json","findings":[],"dropped":[{"index":1,"reason":"bad"},{"index":3,"reason":"worse"}]}"#
        try await rig.store.write(Data(pass1.utf8), .pass1(1), run: state.id)
        let pipeline = FakePipeline()
        await pipeline.setReport(.success(report(state.id, entries)))
        let model = ReportViewModel(runID: state.id, store: rig.store, pipeline: pipeline)

        await model.load()

        #expect(model.droppedCount == 2)
        #expect(model.droppedNote == "2 notes from the video couldn't be included. Review the video to be sure nothing was missed.")

        // One entry reads in the singular.
        let one = #"{"rawResponse":"x","findings":[],"dropped":[{"index":0,"reason":"bad"}]}"#
        try await rig.store.write(Data(one.utf8), .pass1(1), run: state.id)
        await model.load()
        #expect(model.droppedNote == "1 note from the video couldn't be included. Review the video to be sure nothing was missed.")
    }

    @Test func noDroppedFindingsMeansNoNote() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .rendered; $0.revision = 1 }
        let pipeline = FakePipeline()
        await pipeline.setReport(.success(report(state.id, [])))
        let model = ReportViewModel(runID: state.id, store: rig.store, pipeline: pipeline)

        // No pass1.json at all (an older run), then one with an empty or missing `dropped`.
        await model.load()
        #expect(model.droppedNote == nil)
        try await rig.store.write(Data(#"{"rawResponse":"x","findings":[],"dropped":[]}"#.utf8), .pass1(1), run: state.id)
        await model.load()
        #expect(model.droppedNote == nil)
        try await rig.store.write(Data(#"{"rawResponse":"x","findings":[]}"#.utf8), .pass1(1), run: state.id)
        await model.load()
        #expect(model.droppedNote == nil)
        try await rig.store.write(Data("garbage".utf8), .pass1(1), run: state.id)
        await model.load()
        #expect(model.droppedNote == nil)
    }

    @Test func reportLoadFailureShowsErrorNotBlank() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun()
        let pipeline = FakePipeline()  // default: report not found
        let model = ReportViewModel(runID: state.id, store: rig.store, pipeline: pipeline)

        await model.load()

        guard case .failed(let message) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(message == "Couldn't open this report. Go back and try again.")
        #expect(!model.isEmpty)  // an error is not "no findings"
    }

    @Test func reportSectionsFollowSortOrder() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .rendered; $0.revision = 1 }
        let entries = [
            ReportFinding(finding: finding("f1", .red, component: "Brakes"), hasArrow: true),
            ReportFinding(finding: finding("f2", .yellow, component: "Tires"), hasArrow: true),
            ReportFinding(finding: finding("f3", .red, component: "Rotor"), hasArrow: false),
            ReportFinding(finding: finding("f4", .green, component: "Battery"), hasArrow: true),
            ReportFinding(finding: finding("f5", .yellow, component: "Belt"), hasArrow: true),
        ]
        let pipeline = FakePipeline()
        await pipeline.setReport(.success(report(state.id, entries)))
        let model = ReportViewModel(runID: state.id, store: rig.store, pipeline: pipeline)

        await model.load()

        #expect(model.sections.map(\.severity) == [.red, .yellow, .green])
        #expect(model.sections[0].cards.map(\.component) == ["Brakes", "Rotor"])
        #expect(model.sections[1].cards.map(\.component) == ["Tires", "Belt"])
        #expect(model.sections[2].cards.map(\.component) == ["Battery"])
        #expect(model.counts.map(\.count) == [2, 2, 1])
        #expect(model.counts.map(\.severity) == [.red, .yellow, .green])
        #expect(!model.isEmpty)
    }

    @Test func longSummaryAndNilMeasuredValueDoNotBreakCard() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .rendered; $0.revision = 1 }
        let longSummary = String(repeating: "The rear brake pad is worn thin and should be replaced soon. ", count: 60)
        let entries = [
            ReportFinding(finding: finding("f1", .red, measured: nil, summary: longSummary), hasArrow: false),
            ReportFinding(finding: finding("f2", .green, measured: "12.6 V"), hasArrow: true),
        ]
        let pipeline = FakePipeline()
        await pipeline.setReport(.success(report(state.id, entries)))
        let model = ReportViewModel(runID: state.id, store: rig.store, pipeline: pipeline)

        await model.load()

        let cards = model.sections.flatMap(\.cards)
        #expect(cards.count == 2)
        #expect(cards[0].measuredValue == nil, "no measurement: the card omits the line")
        #expect(cards[0].customerSummary == longSummary)
        #expect(!cards[0].hasArrow)
        #expect(cards[0].transcript == "Front pads at three mil.")
        #expect(cards[1].measuredValue == "12.6 V")
    }

    @Test func cardImagePrefersAnnotatedThenFrameThenNone() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .rendered; $0.revision = 2 }
        let entries = [
            ReportFinding(finding: finding("f1", .red), hasArrow: true),
            ReportFinding(finding: finding("f2", .yellow), hasArrow: false),
            ReportFinding(finding: finding("f3", .green), hasArrow: false),
        ]
        // The newest revision (2) has no report yet; revision 1 does, and its files are used.
        try await rig.writeReport(report(state.id, entries), revision: 1, run: state.id)
        try await rig.store.write(Data([1]), .annotated(1, "f1"), run: state.id)
        try await rig.store.write(Data([1]), .frame(1, "f1"), run: state.id)
        try await rig.store.write(Data([1]), .frame(1, "f2"), run: state.id)
        let pipeline = FakePipeline()
        await pipeline.setReport(.success(report(state.id, entries)))
        let model = ReportViewModel(runID: state.id, store: rig.store, pipeline: pipeline)

        await model.load()

        let cards = model.sections.flatMap(\.cards)
        #expect(cards[0].imageURL == rig.store.url(for: .annotated(1, "f1"), run: state.id))
        #expect(cards[1].imageURL == rig.store.url(for: .frame(1, "f2"), run: state.id))
        #expect(cards[2].imageURL == nil)
    }

    @Test func reportShowsInspectionDateAndNoArrowNoteOnlyWithAFrame() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .rendered; $0.revision = 1 }
        let entries = [
            ReportFinding(finding: finding("f1", .red), hasArrow: false),
            ReportFinding(finding: finding("f2", .yellow), hasArrow: false),
            ReportFinding(finding: finding("f3", .green), hasArrow: true),
        ]
        try await rig.writeReport(report(state.id, entries), revision: 1, run: state.id)
        try await rig.store.write(Data([1]), .frame(1, "f1"), run: state.id)
        let pipeline = FakePipeline()
        await pipeline.setReport(.success(report(state.id, entries)))
        let model = ReportViewModel(runID: state.id, store: rig.store, pipeline: pipeline)
        #expect(model.inspectionDate == nil)

        await model.load()

        #expect(model.inspectionDate == state.createdAt)
        let cards = model.sections.flatMap(\.cards)
        #expect(cards[0].showsNoArrowNote, "a frame exists but no arrow was placed on it")
        #expect(!cards[1].showsNoArrowNote, "no image at all: nothing to say about an arrow")
        #expect(!cards[2].showsNoArrowNote, "has an arrow")
    }

    // MARK: Processing

    /// Review Focus 3: the failure is readable and Retry restarts the run.
    @Test func failedRunExposesMessageAndRetry() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun {
            $0.stage = .failed
            $0.failedStage = .uploading
            $0.failureMessage = "Gemini quota is exhausted."
        }
        let pipeline = FakePipeline()
        let model = runModel(rig, run: state.id, pipeline: pipeline)

        await model.observe()

        #expect(model.failureMessage == "Gemini quota is exhausted.")
        #expect(model.canRetry)
        #expect(!model.isActive)
        #expect(!model.isPartial)
        #expect(await pipeline.startedRuns.isEmpty, "a failed run waits for Retry; it is not restarted on open")

        await model.retry()

        #expect(await pipeline.startedRuns == [state.id])
    }

    @Test func failedRunWithReportOffersViewing() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun {
            $0.stage = .failed
            $0.failedStage = .pass2Done
            $0.failureMessage = "1 of 2 findings could not be located."
            $0.revision = 1
        }
        try await rig.writeReport(
            report(state.id, [ReportFinding(finding: finding("f1", .red), hasArrow: false)]), revision: 1, run: state.id)
        let model = runModel(rig, run: state.id)

        await model.observe()

        #expect(model.isPartial)
        #expect(model.canOpenReport)
        #expect(model.canRetry)
        #expect(model.partialMessage == "You can open the report now, or try again to place the missing arrows.")
        // A report exists, so the header is neutral: not the red "Something went wrong".
        #expect(model.partialHeader == "Report ready (some arrows missing)")
        #expect(model.headerState == .partial)
        #expect(model.statusText == "Report ready (some arrows missing)")
        #expect(!model.isFinished, "a partial run does not auto-open the report")
    }

    @Test func stageTextCoversEveryStage() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun()
        let model = runModel(rig, run: state.id)
        #expect(model.statusText == "Saving video\u{2026}")  // before the state is read

        let expected: [(RunStage, String)] = [
            (.saved, "Compressing\u{2026}"), (.compressed, "Uploading\u{2026}"), (.uploading, "Uploading\u{2026}"),
            (.uploaded, "Writing up your notes\u{2026}"), (.pass1Done, "Locating parts in the frames\u{2026}"),
            (.pass2Done, "Drawing arrows\u{2026}"), (.rendered, "Done"),
        ]
        for (stage, text) in expected {
            #expect(RunViewModel.statusText(for: stage) == text, "\(stage)")
        }
    }

    @Test func processingKeepsScreenAwakeOnlyWhileRunning() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .uploading }
        var rendered = state
        rendered.stage = .rendered
        let idle = FakeIdleTimer()
        let pipeline = FakePipeline(batches: [[], [rendered]])
        let model = runModel(rig, run: state.id, pipeline: pipeline, idle: idle)

        await model.observe()  // reads `.uploading`; the stream ends with no news
        #expect(!idle.current, "not visible yet")
        model.screenAppeared()
        #expect(idle.current, "active and visible keeps the screen awake")
        #expect(model.isActive)

        await model.observe()  // second subscription delivers `.rendered`
        #expect(model.isFinished)
        #expect(!idle.current, "a finished run lets the screen sleep")

        // Visible again with an active run, then leaving the screen restores the setting.
        var again = rendered
        again.stage = .compressed
        let pipeline2 = FakePipeline(batches: [[again]])
        let idle2 = FakeIdleTimer()
        let model2 = runModel(rig, run: state.id, pipeline: pipeline2, idle: idle2)
        model2.screenAppeared()
        await model2.observe()
        #expect(idle2.current)
        model2.screenDisappeared()
        #expect(!idle2.current)
    }

    @Test func processingShowsTheKeepOpenHintOnlyWhileTheRunIsActive() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        #expect(RunViewModel.keepOpenHint == "Keep MechView open until the report is ready.")

        let working = try await rig.makeRun { $0.stage = .uploading }
        let workingModel = runModel(rig, run: working.id)
        #expect(workingModel.keepOpenHint == nil, "nothing loaded yet")
        await workingModel.observe()
        #expect(workingModel.keepOpenHint == "Keep MechView open until the report is ready.")

        let done = try await rig.makeRun { $0.stage = .rendered }
        let doneModel = runModel(rig, run: done.id)
        await doneModel.observe()
        #expect(doneModel.keepOpenHint == nil)

        let failed = try await rig.makeRun {
            $0.stage = .failed; $0.failedStage = .uploading; $0.failureMessage = "Network lost."
        }
        let failedModel = runModel(rig, run: failed.id)
        await failedModel.observe()
        #expect(failedModel.keepOpenHint == nil)
    }

    @Test func subscribeBeforeReadingStateDoesNotMissUpdates() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .uploading }
        let newer: RunState = {
            var copy = state
            copy.stage = .pass1Done
            copy.findingCount = 3
            return copy
        }()
        let pipeline = FakePipeline(keepsStreamsOpen: true)
        // Reading the store (which still says `.uploading`) is when the pipeline moves on. The
        // update is only delivered if the view model subscribed before it read.
        let store = HookedStore(base: rig.store, beforeStateRead: { await pipeline.sendAndFinish(newer) })
        let model = RunViewModel(
            runID: state.id, store: store, pipeline: pipeline, configProvider: FixedConfig(),
            idleTimer: FakeIdleTimer())

        await model.observe()

        #expect(model.state?.stage == .pass1Done)
        #expect(model.statusText == "Locating parts in the frames\u{2026}")
        #expect(await pipeline.subscriptions == 1)
    }

    /// The dialog resets its binding (which cancels) right after the button action, before any
    /// deferred work runs. The claim made synchronously in the action must survive that.
    @Test func confirmedImportSurvivesTheDialogBindingReset() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let pipeline = FakePipeline()
        let copy = try rig.makePickerCopy()
        let model = homeModel(rig, pipeline: pipeline, duration: 300)
        #expect(await model.importVideo(copy) == .needsConfirmation)

        let claimed = try #require(model.claimPendingImport())   // button action
        model.cancelPendingImport()                              // binding reset
        #expect(exists(copy), "cancel after a claim must not delete the claimed copy")
        #expect(!model.pendingLongImport)

        let outcome = await model.runConfirmedImport(claimed)    // deferred Task body
        guard case .started(let runID) = outcome else {
            Issue.record("expected .started, got \(outcome)")
            return
        }
        await model.pipelineStartTask?.value
        #expect(!exists(copy))
        #expect(try await rig.store.listRuns().map(\.id) == [runID])
        #expect(await pipeline.startedRuns == [runID])
    }

    /// After "Analyze anyway" the copy runs with the picker's spinner already gone: the model keeps
    /// its own busy flag from the claim to the end of the import.
    @Test func confirmedImportIsBusyFromClaimToEnd() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let copy = try rig.makePickerCopy()
        let model = homeModel(rig, duration: 300)
        #expect(await model.importVideo(copy) == .needsConfirmation)
        #expect(!model.isImportingConfirmed, "waiting in the dialog is not importing")

        let claimed = try #require(model.claimPendingImport())
        #expect(model.isImportingConfirmed)
        model.cancelPendingImport()  // the dialog's binding reset
        #expect(model.isImportingConfirmed)

        _ = await model.runConfirmedImport(claimed)
        #expect(!model.isImportingConfirmed)

        // Nothing to claim: the flag stays off.
        #expect(model.claimPendingImport() == nil)
        #expect(!model.isImportingConfirmed)
    }

    @Test func openingAReportNeverPushesTheSameReportTwice() {
        let id = UUID(), other = UUID()
        let processing = Route.processing(id)

        // The finished Processing screen is replaced, so Back returns to Home.
        #expect(RootNavigation.pushingReport(id, onto: [processing], replacing: processing) == [.report(id)])
        // A double tap on "Open report": the report is already on top.
        #expect(RootNavigation.pushingReport(id, onto: [processing, .report(id)], replacing: nil) == [processing, .report(id)])
        // The run finishing while its partial report is open on top of Processing.
        #expect(RootNavigation.pushingReport(id, onto: [processing, .report(id)], replacing: processing) == [processing, .report(id)])
        // Opening the report from a partial Processing screen keeps Processing underneath.
        #expect(RootNavigation.pushingReport(id, onto: [processing], replacing: nil) == [processing, .report(id)])
        // A different run's report on top does not block this one.
        #expect(RootNavigation.pushingReport(id, onto: [.report(other)], replacing: nil) == [.report(other), .report(id)])
    }

    @Test func theBuildStampNamesTheVersionAndTheBuildTime() {
        let text = BuildInfo.text
        #expect(text.hasPrefix("Version "))
        #expect(text.contains("built"), "Two installs of the same version are told apart by their build time")
    }

    @MainActor
    @Test func aFinishedRunIsFreshUntilItsReportTakesTheSearch() {
        let tracker = FreshRuns()
        let id = UUID(), other = UUID()
        #expect(!tracker.contains(id), "A run opened from Home is never fresh")
        tracker.markFinished(id)
        #expect(tracker.contains(id))
        #expect(!tracker.contains(other))
        tracker.consume(id)
        #expect(!tracker.contains(id), "One search per finished run")
    }

    @Test func cancelWithoutClaimDeletesTheTempCopy() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let copy = try rig.makePickerCopy()
        let model = homeModel(rig, duration: 300)
        #expect(await model.importVideo(copy) == .needsConfirmation)

        model.cancelPendingImport()

        #expect(!exists(copy))
        #expect(!model.pendingLongImport)
        #expect(model.claimPendingImport() == nil)
        #expect(try await rig.store.listRuns().isEmpty)
    }

    @Test func claimingTwiceReturnsNilTheSecondTime() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let copy = try rig.makePickerCopy()
        let model = homeModel(rig, duration: 300)
        #expect(await model.importVideo(copy) == .needsConfirmation)

        #expect(model.claimPendingImport() != nil)
        #expect(model.claimPendingImport() == nil)
        #expect(exists(copy), "claiming alone deletes nothing")
    }

    @Test func headerShowsWorkingNotFailureWhileRetrying() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let failed = try await rig.makeRun { $0.stage = .failed; $0.failureMessage = "boom" }
        let done = try await rig.makeRun { $0.stage = .rendered }

        let failedModel = runModel(rig, run: failed.id, pipeline: GatedPipeline())
        await failedModel.observe()
        #expect(failedModel.headerState == .failed)

        let doneModel = runModel(rig, run: done.id)
        await doneModel.observe()
        #expect(doneModel.headerState == .done)

        // While `start` is still running for the retry, the old failure must not show.
        let gated = GatedPipeline()
        let retrying = runModel(rig, run: failed.id, pipeline: gated)
        await retrying.observe()
        let retryTask = Task { await retrying.retry() }
        await gated.waitUntilStartCalled()
        #expect(retrying.headerState == .working)
        #expect(retrying.statusText == "Trying again\u{2026}")
        #expect(retrying.failureMessage == nil)
        await gated.releaseStart()
        await retryTask.value
        #expect(retrying.headerState == .failed, "back to the stored state once the retry call returns")
    }

    @Test func processingStepsUseScribeNotDiagnosisWording() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .pass1Done }
        let model = runModel(rig, run: state.id)
        await model.observe()
        #expect(model.steps.map(\.title) == ["Prepare video", "Upload", "Write up notes", "Locate parts", "Draw arrows"])
        #expect(model.steps.map(\.status) == [.done, .done, .done, .current, .pending])
        #expect(model.steps.map(\.accessibilityStatus) == ["done", "done", "done", "in progress", "waiting"])
        #expect(ProgressStep(title: "x", status: .failed).accessibilityStatus == "failed")
    }

    @Test func stepsNeverMentionCalloutsOrDefects() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun()
        let model = runModel(rig, run: state.id)
        let words = (model.steps.map(\.title) + ([.saved, .compressed, .uploading, .uploaded, .pass1Done, .pass2Done, .rendered, .failed] as [RunStage])
            .map { RunViewModel.statusText(for: $0) })
            .joined(separator: " ").lowercased()
        #expect(!words.contains("callout"))
        #expect(!words.contains("defect"))
        #expect(!words.contains("analy"))
    }

    @Test func runLoadFailureSaysWhatToDo() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let model = runModel(rig, run: UUID())  // no such run
        await model.observe()
        #expect(model.loadError == "Couldn't open this inspection. Go back and try again.")
    }

    @Test func homeListLoadFailureUsesItsOwnNeutralAlert() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        struct Boom: Error {}
        let store = HookedStore(base: rig.store, listRunsError: Boom())
        let model = HomeViewModel(
            store: store, pipeline: FakePipeline(), configProvider: FixedConfig(), keyProblem: nil,
            durationLoader: { _ in 30 }, freeBytes: { 10_000_000_000 })
        await model.refresh()
        #expect(model.errorMessage == "Couldn't load your inspections. Close and reopen MechView to try again.")
        #expect(model.errorTitle == "Couldn't complete that")

        // A video problem keeps the video alert title.
        let copy = try rig.makePickerCopy()
        let short = homeModel(rig, duration: 0.4)
        _ = await short.importVideo(copy)
        #expect(short.errorTitle == "Can't use that video")
    }

    @Test func homeEmptyStateDoesNotInviteAnImportThatIsDisabled() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let ready = homeModel(rig)
        #expect(ready.emptyDescription == "Pick a walkaround video to make a report.")
        let blocked = homeModel(rig, keyProblem: "No key")
        #expect(blocked.emptyDescription == "Fix the setup issue above to start an inspection.")
    }

    // MARK: Retry

    /// While a retry runs the screen must look like work in progress: awake, no red step, and the
    /// run's own stage text as soon as the pipeline moves it off `.failed`.
    @Test func retryKeepsScreenAwakeAndShowsProgressUntilTheStageMovesOn() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let failed = try await rig.makeRun {
            $0.stage = .failed; $0.failedStage = .uploading; $0.failureMessage = "Network lost."
        }
        let pipeline = LivePipeline()
        let idle = FakeIdleTimer()
        let model = runModel(rig, run: failed.id, pipeline: pipeline, idle: idle)
        model.screenAppeared()
        let observing = Task { await model.observe() }
        await waitUntil { model.state != nil }
        #expect(model.headerState == .failed)
        #expect(!idle.current, "a failed run lets the screen sleep")
        #expect(model.steps.map(\.status) == [.done, .failed, .pending, .pending, .pending])

        let retrying = Task { await model.retry() }
        await pipeline.waitUntilStartCalled()
        #expect(idle.current, "the retried upload keeps the screen awake")
        #expect(model.isActive)
        #expect(model.statusText == "Trying again\u{2026}")
        #expect(model.steps.map(\.status) == [.done, .current, .pending, .pending, .pending], "no red step while retrying")
        #expect(model.failureMessage == nil)

        // The pipeline resets the run (as the real one does) and the retry text goes away at once.
        var resumed = failed
        resumed.stage = .compressed
        resumed.failedStage = nil
        resumed.failureMessage = nil
        await pipeline.send(resumed)
        await waitUntil { model.stage == .compressed }
        #expect(model.isRetrying, "start has not returned yet")
        #expect(model.statusText == "Uploading\u{2026}")
        #expect(model.headerState == .working)
        #expect(model.steps.map(\.status) == [.done, .current, .pending, .pending, .pending])

        await pipeline.releaseStart()
        await retrying.value
        #expect(idle.current, "still active once the retry call has returned")
        observing.cancel()
    }

    @Test func retryThatFailsAgainLetsTheScreenSleepAndShowsTheFailure() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let failed = try await rig.makeRun {
            $0.stage = .failed; $0.failedStage = .uploading; $0.failureMessage = "Network lost."
        }
        let pipeline = LivePipeline()
        let idle = FakeIdleTimer()
        let model = runModel(rig, run: failed.id, pipeline: pipeline, idle: idle)
        model.screenAppeared()
        let observing = Task { await model.observe() }
        await waitUntil { model.state != nil }

        let retrying = Task { await model.retry() }
        await pipeline.waitUntilStartCalled()
        await pipeline.releaseStart()
        await retrying.value

        #expect(model.headerState == .failed)
        #expect(model.failureMessage == "Network lost.")
        #expect(!idle.current)
        #expect(model.steps.map(\.status) == [.done, .failed, .pending, .pending, .pending])
        observing.cancel()
    }

    // MARK: Revisions

    /// r1 rendered; a Playground rerun created r2, which failed before Pass 2: there is no r2 report.
    @Test func failedRerunWithOnlyAnOlderReportIsFailedNotPartial() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun {
            $0.stage = .failed; $0.failedStage = .uploading; $0.failureMessage = "Upload failed."
            $0.revision = 2; $0.findingCount = 1; $0.worstSeverity = .red
        }
        try await rig.writeReport(
            report(state.id, [ReportFinding(finding: finding("f1", .red), hasArrow: true)]), revision: 1, run: state.id)
        let home = homeModel(rig)
        await home.refresh()
        let row = try #require(home.rows.first)
        #expect(row.status == .failed)
        #expect(row.route == .processing(state.id))

        let model = runModel(rig, run: state.id)
        await model.observe()
        #expect(model.canRetry)
        #expect(!model.isPartial, "the old report is not this revision's")
        #expect(!model.canOpenReport)
        #expect(model.failureMessage == "Upload failed.")
    }

    @Test func failedRerunInPass2WithItsOwnReportIsPartial() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun {
            $0.stage = .failed; $0.failedStage = .pass2Done; $0.failureMessage = "1 of 2 could not be located."
            $0.revision = 2; $0.findingCount = 2
        }
        let entries = [ReportFinding(finding: finding("f1", .red), hasArrow: false)]
        try await rig.writeReport(report(state.id, entries), revision: 1, run: state.id)
        try await rig.writeReport(report(state.id, entries), revision: 2, run: state.id)
        let home = homeModel(rig)
        await home.refresh()
        #expect(home.rows.first?.status == .partial)

        let model = runModel(rig, run: state.id)
        await model.observe()
        #expect(model.isPartial)
        #expect(model.canOpenReport)
    }

    @Test func rerunInProgressShowsProcessingNotReady() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .pass1Done; $0.revision = 2; $0.findingCount = 3 }
        try await rig.writeReport(report(state.id, []), revision: 1, run: state.id)
        let home = homeModel(rig)
        await home.refresh()
        let row = try #require(home.rows.first)
        #expect(row.status == .processing)
        #expect(row.route == .processing(state.id))
    }

    // MARK: Races

    /// The store is written before an update is published, so an update buffered during the initial
    /// read can be older than the state that was read. It must not win.
    @Test func bufferedOlderUpdateDoesNotRegressTheLoadedState() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let rendered = try await rig.makeRun { $0.stage = .rendered; $0.revision = 1 }
        var older = rendered
        older.stage = .uploaded
        let model = runModel(rig, run: rendered.id, pipeline: FakePipeline(batches: [[older]]))

        await model.observe()

        #expect(model.stage == .rendered)
        #expect(model.isFinished)
    }

    @Test func overlappingRefreshesNeverApplyAnOlderResultOverANewerOne() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        try await rig.makeRun()
        let gate = FirstCallGate()
        let store = HookedStore(base: rig.store, afterListRuns: { await gate.pass() })
        let model = HomeViewModel(
            store: store, pipeline: FakePipeline(), configProvider: FixedConfig(), keyProblem: nil,
            durationLoader: { _ in 30 }, freeBytes: { 10_000_000_000 })

        let first = Task { await model.refresh() }  // reads one run, then waits
        await gate.waitUntilReached()
        try await rig.makeRun()
        await model.refresh()  // reads two runs and finishes first
        #expect(model.rows.count == 2)

        await gate.open()
        await first.value
        #expect(model.rows.count == 2, "the older refresh (one run) must not overwrite the newer one")
    }

    // MARK: Auto-resume

    @Test func openingAnOrphanedActiveRunResumesItExactlyOnce() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .uploading }
        let pipeline = FakePipeline()
        let model = runModel(rig, run: state.id, pipeline: pipeline)

        await model.observe()
        await model.resumeTask?.value

        #expect(await pipeline.startedRuns == [state.id])
    }

    /// A run being resumed carries the settings it was started with, not the Playground's current ones.
    @Test func resumeUsesTheRevisionsSavedConfigWhenThereIsOne() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .uploading }
        let saved = GeminiRunConfig(modelID: "gemini-saved-model", fps: 2.0)
        let revision = try await rig.store.beginRevision(for: state.id, config: saved)
        let pipeline = FakePipeline()
        let model = runModel(rig, run: state.id, pipeline: pipeline)

        await model.observe()
        await model.resumeTask?.value

        #expect(revision == 1)
        #expect(await pipeline.startConfigs.map(\.modelID) == ["gemini-saved-model"])
        #expect(await pipeline.startConfigs.first?.fps == 2.0)
    }

    @Test func resumeFallsBackToTheLiveConfigWithoutASavedOne() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .saved }  // revision 0: nothing saved yet
        let pipeline = FakePipeline()
        let model = runModel(rig, run: state.id, pipeline: pipeline)

        await model.observe()
        await model.resumeTask?.value

        #expect(await pipeline.startConfigs == [GeminiRunConfig()])
    }

    // MARK: Redaction

    @Test func theLoadedKeyNeverReachesTheScreenInErrorText() async throws {
        let key = "plain-looking-secret-0123456789"
        let redactor = TextRedactor(secrets: [key])
        let rig = Rig()
        defer { rig.cleanUp() }

        // Pipeline failure text on the Processing screen.
        let failed = try await rig.makeRun {
            $0.stage = .failed
            $0.failedStage = .uploading
            $0.failureMessage = "Upload to https://x.test/up?key=\(key) failed: \(key) was rejected."
        }
        let runModel = RunViewModel(
            runID: failed.id, store: rig.store, pipeline: FakePipeline(), configProvider: FixedConfig(),
            idleTimer: FakeIdleTimer(), redactor: redactor)
        await runModel.observe()
        let shown = try #require(runModel.failureMessage)
        #expect(!shown.contains(key), "\(shown)")
        #expect(shown.contains("***"))

        // Report load failure.
        struct KeyLeakingError: LocalizedError {
            let text: String
            var errorDescription: String? { text }
        }
        let pipeline = FakePipeline()
        await pipeline.setReport(.failure(KeyLeakingError(text: "Could not read, token \(key).")))
        let reportModel = ReportViewModel(runID: failed.id, store: rig.store, pipeline: pipeline, redactor: redactor)
        await reportModel.load()
        guard case .failed(let message) = reportModel.phase else {
            Issue.record("expected .failed, got \(reportModel.phase)")
            return
        }
        #expect(!message.contains(key), "\(message)")

        // The environment built from a real-looking key masks it.
        let environment = AppEnvironment(
            rootDirectory: rig.folder.appendingPathComponent("Env"),
            infoDictionary: ["GEMINI_API_KEY": key])
        #expect(!environment.redactor("failed with \(key)").contains(key))
        #expect(TextRedactor()("nothing secret") == "nothing secret")
    }

    @Test func openingAFinishedRunStartsNothing() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .rendered }
        let pipeline = FakePipeline()
        let model = runModel(rig, run: state.id, pipeline: pipeline)

        await model.observe()
        await model.resumeTask?.value

        #expect(model.resumeTask == nil)
        #expect(await pipeline.startedRuns.isEmpty)
    }

    @Test func idleTimerIsOffWhenTheRunEndsFailed() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .uploading }
        var failed = state
        failed.stage = .failed
        failed.failureMessage = "offline"
        let idle = FakeIdleTimer()
        let model = runModel(rig, run: state.id, pipeline: FakePipeline(batches: [[failed]]), idle: idle)
        model.screenAppeared()

        await model.observe()  // reads `.uploading`, then the stream delivers `.failed`

        #expect(idle.values.contains(true), "awake while the run was active")
        #expect(model.stage == .failed)
        #expect(!idle.current, "a failed run lets the screen sleep")
    }

    // MARK: Catch-up and terminal failures (Task 17 B1)

    /// An orphaned run stored at `.uploaded` resumes, the expired file has to be uploaded again, and that
    /// fails offline: the failure names an EARLIER stage (`.uploading`) than the stored one. It is the
    /// run's last word and must not be dropped as "behind", or the spinner and idle timer never stop.
    @Test func resumeThatFailsAtAnEarlierStageEndsFailedAndReleasesTheIdleTimer() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .uploaded; $0.revision = 1 }
        let pipeline = LivePipeline()
        let idle = FakeIdleTimer()
        let model = runModel(rig, run: state.id, pipeline: pipeline, idle: idle)
        model.screenAppeared()
        let observing = Task { await model.observe() }
        await pipeline.waitUntilStartCalled()  // the orphan was resumed
        await waitUntil { model.state != nil }
        #expect(idle.current, "awake while the resumed run is active")

        var failed = state
        failed.stage = .failed
        failed.failedStage = .uploading
        failed.failureMessage = "The Internet connection appears to be offline."
        await pipeline.send(failed)
        await waitUntil { model.stage == .failed }

        #expect(model.stage == .failed)
        #expect(model.headerState == .failed)
        #expect(model.failureMessage == "The Internet connection appears to be offline.")
        #expect(!model.isActive)
        #expect(!idle.current, "the screen may sleep again")
        await pipeline.releaseStart()
        observing.cancel()
    }

    /// Same case through a stream that already holds the failure when the screen opens.
    @Test func bufferedFailureAtAnEarlierStageIsNotDroppedAsBehind() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .pass1Done; $0.revision = 1 }
        var failed = state
        failed.stage = .failed
        failed.failedStage = .compressed
        failed.failureMessage = "The original video is missing."
        let idle = FakeIdleTimer()
        let model = runModel(rig, run: state.id, pipeline: FakePipeline(batches: [[failed]]), idle: idle)
        model.screenAppeared()

        await model.observe()

        #expect(model.stage == .failed)
        #expect(!idle.current)
    }

    /// The exemption is for the same revision only: a failure from an older revision is still stale.
    @Test func failureFromAnOlderRevisionIsStillDropped() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let state = try await rig.makeRun { $0.stage = .uploaded; $0.revision = 2 }
        var oldFailure = state
        oldFailure.stage = .failed
        oldFailure.revision = 1
        oldFailure.failedStage = .pass1Done
        let model = runModel(rig, run: state.id, pipeline: FakePipeline(batches: [[oldFailure]]))

        await model.observe()

        #expect(model.stage == .uploaded)
        #expect(model.state?.revision == 2)
    }

    // MARK: Home list

    @Test func homeListShowsCountAndWorstSeverityFromState() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let done = try await rig.makeRun {
            $0.stage = .rendered; $0.revision = 1; $0.findingCount = 4; $0.worstSeverity = .red
        }
        // A finished run whose rerun just dropped its stage is in progress again.
        let rerunning = try await rig.makeRun {
            $0.stage = .uploaded; $0.revision = 2; $0.findingCount = 2; $0.worstSeverity = .yellow
        }
        try await rig.writeReport(report(rerunning.id, []), revision: 1, run: rerunning.id)
        let inProgress = try await rig.makeRun { $0.stage = .uploading }
        let failed = try await rig.makeRun { $0.stage = .failed; $0.failureMessage = "x" }
        let partial = try await rig.makeRun {
            $0.stage = .failed; $0.revision = 1; $0.findingCount = 1; $0.worstSeverity = .green
        }
        try await rig.writeReport(report(partial.id, []), revision: 1, run: partial.id)
        let model = homeModel(rig)

        await model.refresh()

        func row(_ id: UUID) throws -> HomeRow { try #require(model.rows.first { $0.id == id }) }
        #expect(model.rows.count == 5)
        #expect(try row(done.id).findingCount == 4)
        #expect(try row(done.id).worstSeverity == .red)
        #expect(try row(done.id).status == .ready)
        #expect(try row(rerunning.id).status == .processing, "a rerun in progress is not ready: its report is the old revision's")
        #expect(try row(rerunning.id).route == .processing(rerunning.id))
        #expect(try row(rerunning.id).findingCount == 2)
        #expect(try row(rerunning.id).worstSeverity == .yellow)
        #expect(try row(inProgress.id).status == .processing)
        #expect(try row(failed.id).status == .failed)
        #expect(try row(partial.id).status == .partial)
        #expect(try row(done.id).route == .report(done.id))
        #expect(try row(inProgress.id).route == .processing(inProgress.id))
        #expect(try row(partial.id).route == .processing(partial.id))
    }

    // MARK: Import

    /// Review Focus 5: refused up front, nothing created, the temp copy is gone.
    @Test func importRejectsTooShortAndLowDisk() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let pipeline = FakePipeline()

        // Too short.
        let shortCopy = try rig.makePickerCopy()
        let shortModel = homeModel(rig, pipeline: pipeline, duration: 0.4)
        let shortOutcome = await shortModel.importVideo(shortCopy)
        guard case .rejected(let shortMessage) = shortOutcome else {
            Issue.record("expected .rejected, got \(shortOutcome)")
            return
        }
        #expect(shortMessage.hasPrefix("That video is too short"))
        #expect(shortModel.errorMessage == shortMessage)
        #expect(!exists(shortCopy))

        // Not enough free space (file 2 000 bytes, 2.5x needed).
        let bigCopy = try rig.makePickerCopy(bytes: 2_000)
        let lowModel = homeModel(rig, pipeline: pipeline, freeBytes: 4_000)
        let lowOutcome = await lowModel.importVideo(bigCopy)
        guard case .rejected(let lowMessage) = lowOutcome else {
            Issue.record("expected .rejected, got \(lowOutcome)")
            return
        }
        #expect(lowMessage.hasPrefix("Not enough free space"))
        #expect(lowModel.errorMessage == lowMessage)
        #expect(!exists(bigCopy))

        #expect(try await rig.store.listRuns().isEmpty, "nothing was created")
        #expect(await pipeline.startedRuns.isEmpty)
    }

    @Test func importLongClipNeedsConfirmation() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let pipeline = FakePipeline()
        let copy = try rig.makePickerCopy()
        let model = homeModel(rig, pipeline: pipeline, duration: 240)

        let outcome = await model.importVideo(copy)

        #expect(outcome == .needsConfirmation)
        #expect(model.pendingLongImport)
        #expect(exists(copy), "kept until the user decides")
        #expect(try await rig.store.listRuns().isEmpty)

        // Cancelling removes the copy and creates nothing.
        model.cancelPendingImport()
        #expect(!model.pendingLongImport)
        #expect(!exists(copy))
        #expect(try await rig.store.listRuns().isEmpty)

        // Confirming creates the run, deletes the copy and starts the pipeline.
        let copy2 = try rig.makePickerCopy()
        #expect(await model.importVideo(copy2) == .needsConfirmation)
        let claimed = try #require(model.claimPendingImport())
        let confirmed = await model.runConfirmedImport(claimed)
        guard case .started(let runID) = confirmed else {
            Issue.record("expected .started, got \(confirmed)")
            return
        }
        await model.pipelineStartTask?.value
        #expect(!exists(copy2))
        #expect(try await rig.store.state(for: runID).durationSeconds == 240)
        #expect(await pipeline.startedRuns == [runID])
    }

    @Test func importOkCreatesRunDeletesTempAndStartsPipeline() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let pipeline = FakePipeline()
        let copy = try rig.makePickerCopy()
        let model = homeModel(rig, pipeline: pipeline, duration: 45)

        let outcome = await model.importVideo(copy)

        guard case .started(let runID) = outcome else {
            Issue.record("expected .started, got \(outcome)")
            return
        }
        await model.pipelineStartTask?.value
        let runs = try await rig.store.listRuns()
        #expect(runs.map(\.id) == [runID])
        #expect(runs.first?.durationSeconds == 45)
        #expect(runs.first?.stage == .saved)
        #expect(exists(rig.store.url(for: .original("original.mov"), run: runID)), "the run folder has its own copy")
        #expect(!exists(copy), "the picker's temp copy is deleted")
        #expect(await pipeline.startedRuns == [runID])
        #expect(model.errorMessage == nil)
    }

    @Test func importDeletesTempWhenDurationCannotBeRead() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let copy = try rig.makePickerCopy()
        let model = HomeViewModel(
            store: rig.store, pipeline: FakePipeline(), configProvider: FixedConfig(), keyProblem: nil,
            durationLoader: { _ in throw MediaError.unreadableDuration }, freeBytes: { 10_000_000_000 })

        let outcome = await model.importVideo(copy)

        guard case .failed = outcome else {
            Issue.record("expected .failed, got \(outcome)")
            return
        }
        #expect(model.errorMessage != nil)
        #expect(!exists(copy))
        #expect(try await rig.store.listRuns().isEmpty)
    }

    // MARK: Key

    @Test func missingKeyDisablesImportWithBanner() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let environment = AppEnvironment(
            rootDirectory: rig.folder.appendingPathComponent("Env"),
            infoDictionary: ["GEMINI_API_KEY": "YOUR_KEY_HERE"])
        let problem = try #require(environment.keyProblem)
        #expect(problem.contains("API key"))

        let pipeline = FakePipeline()
        let model = homeModel(rig, pipeline: pipeline, keyProblem: problem)
        #expect(!model.canImport)
        #expect(model.keyProblem == problem)

        let copy = try rig.makePickerCopy()
        let outcome = await model.importVideo(copy)
        guard case .rejected = outcome else {
            Issue.record("expected .rejected, got \(outcome)")
            return
        }
        #expect(!exists(copy))
        #expect(try await rig.store.listRuns().isEmpty)
        #expect(await pipeline.startedRuns.isEmpty)

        // A real-looking key builds an environment with no problem, and the key is never exposed.
        let ok = AppEnvironment(
            rootDirectory: rig.folder.appendingPathComponent("Env2"),
            infoDictionary: ["GEMINI_API_KEY": "AIza-test-key-123"])
        #expect(ok.keyProblem == nil)
        let missing = AppEnvironment(rootDirectory: rig.folder.appendingPathComponent("Env3"), infoDictionary: [:])
        #expect(missing.keyProblem != nil)
        #expect(!(missing.keyProblem ?? "").contains("AIza"))
    }
}
