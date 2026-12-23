import Foundation
import MechViewKit
import Testing
@testable import MechView

// MARK: - Fakes

private let testKey = "AIzaSy-SECRET-TEST-KEY-123"

/// Records the config of every Pass 1 re-run. Re-runs finish at once.
private actor RecordingPipeline: PipelineControlling {
    private(set) var reruns: [(run: UUID, config: GeminiRunConfig)] = []

    func start(run: UUID, config: GeminiRunConfig) async {}

    func rerunPass1(run: UUID, config: GeminiRunConfig) async {
        reruns.append((run, config))
    }

    func updates() async -> AsyncStream<RunState> {
        AsyncStream { $0.finish() }
    }

    func report(for run: UUID) async throws -> InspectionReport {
        throw ReportPipelineError.reportNotFound(run)
    }
}

/// A pipeline that really starts a revision and then fails, as the real one does on a failed re-run.
private struct FailingRerunPipeline: PipelineControlling {
    let store: any InspectionStore

    func start(run: UUID, config: GeminiRunConfig) async {}

    func rerunPass1(run: UUID, config: GeminiRunConfig) async {
        _ = try? await store.beginRevision(for: run, config: config)
        _ = try? await store.update(run) {
            $0.stage = .failed
            $0.failureMessage = "Gemini rejected the request."
        }
    }

    func updates() async -> AsyncStream<RunState> { AsyncStream { $0.finish() } }

    func report(for run: UUID) async throws -> InspectionReport {
        throw ReportPipelineError.reportNotFound(run)
    }
}

private struct ModelListClient: GeminiClient {
    let result: Result<[String], GeminiError>

    func uploadFile(at: URL, mimeType: String, displayName: String) async throws -> GeminiFile {
        throw GeminiError.malformedResponse
    }

    func file(named: String) async throws -> GeminiFile { throw GeminiError.malformedResponse }

    func generate(model: String, body: Data) async throws -> GeminiResponse { throw GeminiError.malformedResponse }

    func listModels() async throws -> [String] { try result.get() }
}

@MainActor
private final class FakeIdleTimer: IdleTimerControlling {
    private(set) var values: [Bool] = []
    func setDisabled(_ disabled: Bool) { values.append(disabled) }
    func reset() { values = [] }
}

/// A re-run that waits until the test lets it finish.
private actor GatedRerunPipeline: PipelineControlling {
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false

    func start(run: UUID, config: GeminiRunConfig) async {}

    func rerunPass1(run: UUID, config: GeminiRunConfig) async {
        started = true
        for waiter in startWaiters { waiter.resume() }
        startWaiters = []
        if !released { await withCheckedContinuation { gate = $0 } }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        released = true
        gate?.resume()
        gate = nil
    }

    func updates() async -> AsyncStream<RunState> { AsyncStream { $0.finish() } }

    func report(for run: UUID) async throws -> InspectionReport {
        throw ReportPipelineError.reportNotFound(run)
    }
}

/// A temp store, a private `UserDefaults` suite and a recording pipeline.
@MainActor
private struct Rig {
    let folder: URL
    let store: FileInspectionStore
    let suite: String
    let defaults: UserDefaults
    let configStore: PlaygroundConfigStore
    let pipeline = RecordingPipeline()

    init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("PlaygroundTests-\(UUID().uuidString)")
        store = FileInspectionStore(root: folder.appendingPathComponent("Inspections"))
        suite = "mechview.tests.playground.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        configStore = PlaygroundConfigStore(defaults: defaults)
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    @MainActor
    func model(
        pipeline custom: (any PipelineControlling)? = nil,
        client: (any GeminiClient)? = nil,
        idleTimer: any IdleTimerControlling = FakeIdleTimer()
    ) -> PlaygroundViewModel {
        PlaygroundViewModel(
            store: store, pipeline: custom ?? pipeline, client: client, configStore: configStore,
            idleTimer: idleTimer)
    }

    /// A run with an upload record and a first revision.
    func seedRun(createdAt: Date? = nil) async throws -> RunState {
        let source = folder.appendingPathComponent("src-\(UUID().uuidString).mov")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: source)
        var state = try await store.createRun(copying: source, durationSeconds: 30)
        if let createdAt { state.createdAt = createdAt }
        state.stage = .rendered
        state.upload = UploadRecord(
            name: "files/abc", uri: "https://example.test/files/abc", mimeType: "video/mp4",
            uploadedAt: Date(), isActive: true)
        try await store.save(state)
        return state
    }
}

private func finding() -> Finding {
    Finding(
        id: "f1", component: "Front brake pads", severity: .red, category: .safety, timestampSeconds: 3,
        measuredValue: "2 mm", techTranscript: "tt", customerSummary: "Pads are nearly gone.",
        visualTargetHint: "pad")
}

// MARK: - Tests

@MainActor
@Suite struct PlaygroundTests {
    @Test func thinkingOptionsFollowModel() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let model = rig.model()

        model.modelID = "gemini-4-hydrogen"
        #expect(model.thinkingChoices.levels == [.low, .medium, .high, .xhigh])
        #expect(!model.thinkingChoices.usesBudget)

        model.modelID = "gemini-3.5-flash-lite"
        #expect(model.thinkingChoices.levels == [.minimal, .low, .medium, .high])

        model.modelID = "gemini-2.5-flash"
        #expect(model.thinkingChoices.levels.isEmpty)
        #expect(model.thinkingChoices.usesBudget)

        // An unrecognised model has unknown rules: no level is offered, so none can cause a 400.
        model.modelID = "some-other-model"
        #expect(model.thinkingChoices.levels.isEmpty)
        #expect(!model.thinkingChoices.usesBudget)
        #expect(model.thinkingChoices.allowsUnset)
        #expect(model.pass1Thinking == .unset, "no level survives on an unknown model")
        #expect(model.currentConfig?.pass1Thinking == .unset)
        #expect(model.currentConfig?.pass2Thinking == .unset)

        // The selection resets to a valid option when the model changes.
        model.modelID = "gemini-4-hydrogen"
        model.pass1Thinking = .level(.xhigh)
        model.pass2Thinking = .level(.low)
        model.modelID = "gemini-3.5-flash-lite"
        #expect(model.pass1Thinking == .level(.medium), "xhigh is not a Gemini 3 level")
        #expect(model.pass2Thinking == .level(.low), "a level that is still valid stays")

        model.pass1Thinking = .level(.minimal)
        model.modelID = "gemini-4-hydrogen"
        #expect(model.pass1Thinking == .level(.medium), "minimal gives a 400 on Gemini 4")

        model.modelID = "gemini-2.5-flash"
        #expect(model.pass1Thinking == .unset)
        #expect(model.pass2Thinking == .unset)
        model.pass1BudgetText = "2048"
        #expect(model.pass1Thinking == .budget(2048))
        #expect(model.currentConfig?.pass1Thinking == .budget(2048))

        model.modelID = "gemini-4-hydrogen"
        #expect(model.pass1Thinking == .level(.medium), "a budget is not valid on Gemini 4")
        #expect(model.pass2Thinking == .level(.low))
        #expect(model.currentConfig != nil)
    }

    @Test func invalidFpsShowsErrorAndDisablesRerun() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        _ = try await rig.seedRun()
        let model = rig.model()
        await model.load()
        #expect(model.canRerun)
        #expect(model.fpsError == nil)

        for bad in ["0", "-1", "24.5", "NaN", "abc", ""] {
            model.fpsText = bad
            #expect(model.fpsError != nil, "\(bad) should be rejected")
            #expect(!model.canRerun, "\(bad) should disable Re-run")
            #expect(model.currentConfig == nil)
        }
        for good in ["24", "0.5", "1", " 2.5 "] {
            model.fpsText = good
            #expect(model.fpsError == nil, "\(good) should be accepted")
            #expect(model.canRerun)
        }
        model.fpsText = "0.5"
        #expect(model.currentConfig?.fps == 0.5)

        // The stepper moves by half a frame per second and stays inside the range.
        model.fpsText = "1.0"
        model.incrementFPS()
        #expect(model.fpsText == "1.5")
        model.fpsText = "0.5"
        model.decrementFPS()
        #expect(model.fpsText == "0.5")
        model.fpsText = "24"
        model.incrementFPS()
        #expect(model.fpsText == "24.0")
        model.fpsText = "garbage"
        model.incrementFPS()
        #expect(model.fpsError == nil)
    }

    @Test func invalidTemperatureShowsErrorOnlyWhenEnabled() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let model = rig.model()
        model.temperatureText = "abc"
        #expect(model.temperatureError == nil, "an unused temperature is ignored")
        #expect(model.currentConfig?.temperature == nil)
        model.temperatureEnabled = true
        #expect(model.temperatureError != nil)
        #expect(model.currentConfig == nil)
        model.temperatureText = "0.7"
        #expect(model.currentConfig?.temperature == 0.7)
    }

    @Test func resetRestoresDefaultInstruction() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let model = rig.model()
        model.systemInstruction = "Be terse."
        #expect(model.currentConfig?.systemInstruction == "Be terse.")
        model.resetInstruction()
        #expect(model.systemInstruction == DefaultSystemInstruction.text)
        #expect(model.currentConfig?.systemInstruction == DefaultSystemInstruction.text)
    }

    @Test func configRoundTripsThroughUserDefaults() {
        let rig = Rig()
        defer { rig.cleanUp() }
        #expect(rig.configStore.runConfig() == GeminiRunConfig(), "nothing saved gives the default")

        let config = GeminiRunConfig(
            modelID: "gemini-3.5-flash-lite", fps: 2.5, pass1Thinking: .level(.high),
            pass2Thinking: .unset, temperature: 0.4, mediaResolution: .low, pass2Concurrency: 4,
            systemInstruction: "Custom text")
        rig.configStore.save(config)
        // A new store over the same suite (a relaunch) reads it back.
        #expect(PlaygroundConfigStore(defaults: UserDefaults(suiteName: rig.suite)!).runConfig() == config)

        // The view model saves what is on screen and a new one loads it.
        let model = rig.model()
        #expect(model.modelID == "gemini-3.5-flash-lite")
        model.fpsText = "3"
        model.mediaResolution = .high
        model.pass2Concurrency = 6
        model.save()
        let reloaded = rig.model()
        #expect(reloaded.fpsText == "3.0")
        #expect(reloaded.mediaResolution == .high)
        #expect(reloaded.pass2Concurrency == 6)
        #expect(reloaded.systemInstruction == "Custom text")

        rig.configStore.reset()
        #expect(rig.configStore.runConfig() == GeminiRunConfig())
    }

    @Test func corruptSavedConfigFallsBackToDefault() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.defaults.set(Data("{not json".utf8), forKey: PlaygroundConfigStore.key)
        #expect(rig.configStore.runConfig() == GeminiRunConfig())
        rig.defaults.set("a string, not data", forKey: PlaygroundConfigStore.key)
        #expect(rig.configStore.runConfig() == GeminiRunConfig())
        rig.defaults.set(Data(#"{"modelID": 5}"#.utf8), forKey: PlaygroundConfigStore.key)
        #expect(rig.configStore.runConfig() == GeminiRunConfig())
        #expect(rig.model().modelID == GeminiRunConfig().modelID)
    }

    @Test func displayedRequestComesFromCallLogAndHasNoKey() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let run = try await rig.seedRun()
        let revision = try await rig.store.beginRevision(for: run.id, config: GeminiRunConfig())
        // The body even carries the key by accident: the screen must still not show it.
        let body = #"{"contents":[{"parts":[{"text":"hello \#(testKey)"}]}],"systemInstruction":{"parts":[{"text":"sys"}]}}"#
        let log = CallLog(
            method: "POST", path: "/v1beta/models/gemini-4-hydrogen:generateContent",
            redactedHeaders: ["x-goog-api-key": "***", "content-type": "application/json"],
            requestBody: Data(body.utf8), statusCode: 200, durationSeconds: 12.5)
        try await rig.store.write(try JSONEncoder().encode(log), .pass1Call(revision), run: run.id)
        let pass1 = #"{"rawResponse":"{\"findings\":[]} \#(testKey)","findings":[],"dropped":[]}"#
        try await rig.store.write(Data(pass1.utf8), .pass1(revision), run: run.id)

        let model = rig.model()
        await model.load()
        let call = try #require(model.lastCall)
        #expect(call.method == "POST")
        #expect(call.path == "/v1beta/models/gemini-4-hydrogen:generateContent")
        #expect(call.statusCode == 200)
        #expect(call.durationText == "12.5 s")
        #expect(call.headers.contains("x-goog-api-key: ***"))
        #expect(call.requestBody.contains("systemInstruction"))
        #expect(call.requestBody.contains("hello"))
        #expect(model.lastRawResponse?.contains("findings") == true)

        let everything = [call.method, call.path, call.headers, call.requestBody, call.durationText, model.lastRawResponse ?? ""]
            .joined(separator: "\n")
        #expect(!everything.contains(testKey))
        #expect(!everything.contains("AIzaSy"))
        #expect(model.lastRevision == revision)
    }

    @Test func rerunUsesCurrentSettings() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let older = try await rig.seedRun(createdAt: Date(timeIntervalSince1970: 1_000))
        let newer = try await rig.seedRun(createdAt: Date(timeIntervalSince1970: 2_000))
        // A run with neither an upload nor a Pass 1 file is not offered.
        let source = rig.folder.appendingPathComponent("plain.mov")
        try Data([9]).write(to: source)
        _ = try await rig.store.createRun(copying: source, durationSeconds: 5)

        let model = rig.model()
        await model.load()
        #expect(model.runs.map(\.id) == [newer.id, older.id])
        #expect(model.selectedRunID == newer.id, "the newest run is the default")

        // Unsaved edits are what runs.
        model.modelID = "gemini-3.5-flash-lite"
        model.systemInstruction = "Only report brakes."
        model.fpsText = "2"
        model.pass1Thinking = .level(.high)
        model.temperatureEnabled = true
        model.temperatureText = "0.3"
        model.mediaResolution = .low
        model.pass2Concurrency = 3
        await model.select(run: older.id)
        model.startRerun()
        await model.rerunTask?.value

        let calls = await rig.pipeline.reruns
        #expect(calls.count == 1)
        let call = try #require(calls.first)
        #expect(call.run == older.id)
        #expect(call.config.modelID == "gemini-3.5-flash-lite")
        #expect(call.config.systemInstruction == "Only report brakes.")
        #expect(call.config.fps == 2)
        #expect(call.config.pass1Thinking == .level(.high))
        #expect(call.config.temperature == 0.3)
        #expect(call.config.mediaResolution == .low)
        #expect(call.config.pass2Concurrency == 3)
        // Saved first, so the next launch and the next real run use it.
        #expect(rig.configStore.runConfig() == call.config)
        #expect(!model.isRerunning)
    }

    @Test func invalidSettingsNeverReachThePipeline() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        _ = try await rig.seedRun()
        let model = rig.model()
        await model.load()
        model.fpsText = "99"
        model.startRerun()
        #expect(model.rerunTask == nil)
        #expect(await rig.pipeline.reruns.isEmpty)
        #expect(rig.configStore.runConfig() == GeminiRunConfig(), "invalid settings are not saved")
    }

    @Test func failedPass1CallIsShownEvenWithoutAResult() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let run = try await rig.seedRun()
        let first = try await rig.store.beginRevision(for: run.id, config: GeminiRunConfig())
        let pass1 = Pass1Fixture(rawResponse: "raw", findings: [finding()])
        try await rig.store.write(try JSONEncoder().encode(pass1), .pass1(first), run: run.id)
        // r2 failed: a call log with the reason, and no pass1.json.
        let second = try await rig.store.beginRevision(for: run.id, config: GeminiRunConfig())
        let log = CallLog(
            method: "POST", path: "/v1beta/models/m:generateContent", redactedHeaders: [:],
            requestBody: Data(#"{"contents":[]}"#.utf8), statusCode: 500, durationSeconds: 2,
            errorMessage: "Gemini returned HTTP 500: key=\(testKey)")
        try await rig.store.write(try JSONEncoder().encode(log), .pass1Call(second), run: run.id)

        let model = rig.model()
        await model.load()
        let call = try #require(model.lastCall)
        #expect(call.revision == second)
        #expect(call.statusCode == 500)
        let errorText = try #require(call.errorText)
        #expect(errorText.contains("HTTP 500"))
        #expect(!errorText.contains(testKey))
        #expect(model.lastRevision == first, "the findings shown are still the last good ones")
        #expect(model.lastFindings?.count == 1)

        // A first Pass 1 that failed has no result at all, but its request is still there.
        let other = try await rig.seedRun(createdAt: Date(timeIntervalSince1970: 5_000_000_000))
        let revision = try await rig.store.beginRevision(for: other.id, config: GeminiRunConfig())
        try await rig.store.write(try JSONEncoder().encode(log), .pass1Call(revision), run: other.id)
        await model.select(run: other.id)
        #expect(model.lastRevision == nil)
        #expect(model.lastFindings == nil)
        #expect(model.lastCall?.revision == revision)
    }

    @Test func screenStaysAwakeOnlyWhileARerunRunsOnScreen() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        _ = try await rig.seedRun()
        let idle = FakeIdleTimer()
        let model = rig.model(idleTimer: idle)
        await model.load()

        model.screenAppeared()
        #expect(idle.values == [false], "nothing is running yet")
        model.startRerun()
        #expect(idle.values.last == true, "the re-run keeps the screen awake")
        await model.rerunTask?.value
        #expect(idle.values.last == false, "and lets it sleep when the re-run ends")
        #expect(idle.values.contains(true))

        // Leaving the screen mid-run restores the setting at once.
        idle.reset()
        let gate = GatedRerunPipeline()
        let gated = rig.model(pipeline: gate, idleTimer: idle)
        await gated.load()
        gated.screenAppeared()
        gated.startRerun()
        await gate.waitUntilStarted()
        #expect(idle.values.last == true)
        gated.screenDisappeared()
        #expect(idle.values.last == false)
        await gate.release()
        await gated.rerunTask?.value
    }

    @Test func rerunShowsTheNewFindings() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let run = try await rig.seedRun()
        let revision = try await rig.store.beginRevision(for: run.id, config: GeminiRunConfig())
        let pass1 = Pass1Fixture(rawResponse: "raw", findings: [finding()])
        try await rig.store.write(try JSONEncoder().encode(pass1), .pass1(revision), run: run.id)
        let model = rig.model()
        await model.load()
        let result = try #require(model.lastFindings)
        #expect(result.map(\.component) == ["Front brake pads"])
        #expect(model.lastRawResponse == "raw")
        #expect(model.lastCall == nil, "no call log was written for this revision")
    }

    @Test func listModelsErrorIsShownReadably() async {
        let rig = Rig()
        defer { rig.cleanUp() }
        let model = rig.model(client: ModelListClient(result: .failure(.unauthorized)))
        #expect(model.canListModels)
        await model.listModels()
        #expect(model.modelListError == GeminiError.unauthorized.technicalDescription)
        #expect(model.models.isEmpty)
        #expect(!model.isListingModels)

        let none = rig.model(client: nil)
        #expect(!none.canListModels)
        await none.listModels()
        #expect(none.models.isEmpty)
    }

    @Test func modelListSelectionUpdatesModelId() async {
        let rig = Rig()
        defer { rig.cleanUp() }
        let ids = ["gemini-4-hydrogen", "gemini-2.5-flash"]
        let model = rig.model(client: ModelListClient(result: .success(ids)))
        await model.listModels()
        #expect(model.models == ids)
        #expect(model.modelListError == nil)
        model.pass1Thinking = .level(.xhigh)
        model.selectModel("gemini-2.5-flash")
        #expect(model.modelID == "gemini-2.5-flash")
        #expect(model.thinkingChoices.usesBudget)
        #expect(model.pass1Thinking == .unset, "selecting a model resets thinking like typing one does")
    }
}

extension PlaygroundTests {
    @Test func validChangesAreSavedWithoutDone() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let model = rig.model()
        model.fpsText = "2"
        model.systemInstruction = "Only brakes."
        model.pass2Concurrency = 5
        let saved = rig.configStore.runConfig()
        #expect(saved.fps == 2)
        #expect(saved.systemInstruction == "Only brakes.")
        #expect(saved.pass2Concurrency == 5)

        // A model change that also resets thinking is saved as one valid config.
        model.modelID = "gemini-3.5-flash-lite"
        #expect(rig.configStore.runConfig().modelID == "gemini-3.5-flash-lite")
        #expect(rig.configStore.runConfig().pass1Thinking == model.pass1Thinking)
    }

    @Test func invalidChangesLeaveTheLastValidSavedConfig() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let model = rig.model()
        model.fpsText = "3"
        let valid = rig.configStore.runConfig()
        model.fpsText = "99"
        model.modelID = ""
        model.temperatureEnabled = true
        model.temperatureText = "abc"
        #expect(rig.configStore.runConfig() == valid, "invalid settings are never persisted")
        model.save()
        #expect(rig.configStore.runConfig() == valid, "saving while invalid is a no-op")
    }

    @Test func savingOnDisappearWritesTheCurrentConfig() throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let model = rig.model()
        model.fpsText = "4"
        rig.configStore.reset()
        model.save()  // what the view's onDisappear calls
        #expect(rig.configStore.runConfig() == model.currentConfig)
        #expect(rig.configStore.runConfig().fps == 4)
    }

    @Test func modelIDMustBeUsableInAURLPath() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let model = rig.model()
        for bad in ["", "   ", "gemini 4", "a/b", "a:b", "gemini-4?x"] {
            model.modelID = bad
            #expect(model.modelIDError != nil, "\"\(bad)\" should be rejected")
            #expect(model.currentConfig == nil)
            #expect(model.validationErrors.contains { $0 == model.modelIDError })
        }
        for good in ["gemini-4-hydrogen", "gemini-3.5-flash-lite", "models_x.1"] {
            model.modelID = good
            #expect(model.modelIDError == nil, "\(good) should be accepted")
            #expect(model.currentConfig?.modelID == good)
        }
        model.modelID = "  gemini-4-hydrogen "
        #expect(model.currentConfig?.modelID == "gemini-4-hydrogen")
    }

    @Test func emptyModelIDDisablesRerunAndIsNotSaved() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        _ = try await rig.seedRun()
        let model = rig.model()
        await model.load()
        #expect(model.canRerun)
        model.modelID = ""
        #expect(!model.canRerun)
        model.startRerun()
        #expect(model.rerunTask == nil)
        #expect(rig.configStore.runConfig().modelID == GeminiRunConfig().modelID)
    }

    @Test func decimalInputAcceptsCommaAndPoint() {
        #expect(DecimalInput.parse("1,5") == 1.5)
        #expect(DecimalInput.parse("1.5") == 1.5)
        #expect(DecimalInput.parse(" 2 ") == 2)
        for bad in ["abc", "1,5,2", "inf", "-inf", "nan", "", "  ", "1.5.2"] {
            #expect(DecimalInput.parse(bad) == nil, "\"\(bad)\" should be rejected")
        }
    }

    @Test func commaDecimalsWorkForFpsAndTemperature() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let model = rig.model()
        model.fpsText = "1,5"
        #expect(model.fpsError == nil)
        #expect(model.currentConfig?.fps == 1.5)
        model.temperatureEnabled = true
        model.temperatureText = "0,7"
        #expect(model.temperatureError == nil)
        #expect(model.currentConfig?.temperature == 0.7)
        model.fpsText = "1,5,2"
        #expect(model.fpsError != nil)
    }

    @Test func droppedFindingsAreCountedFromPass1File() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let run = try await rig.seedRun()
        let revision = try await rig.store.beginRevision(for: run.id, config: GeminiRunConfig())
        let file = Pass1Fixture(
            rawResponse: "raw", findings: [finding()],
            dropped: [DroppedFinding(index: 1, reason: "missing severity")])
        try await rig.store.write(try JSONEncoder().encode(file), .pass1(revision), run: run.id)
        let model = rig.model()
        await model.load()
        #expect(model.lastFindings?.count == 1)
        #expect(model.lastDroppedCount == 1)
    }

    @Test func ignoredRerunIsReportedAsBusyNotAsTheOldFailure() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let run = try await rig.seedRun()
        try await rig.store.update(run.id) {
            $0.stage = .failed
            $0.failureMessage = "Old failure from last time."
        }
        // `RecordingPipeline` returns at once and leaves the state alone, like a pipeline that is
        // already driving this run and ignores the request.
        let model = rig.model()
        await model.load()
        model.startRerun()
        await model.rerunTask?.value
        #expect(model.rerunError == "This run is busy; try again when it finishes.")
        #expect(!model.isRerunning)
    }

    @Test func realRerunFailureIsStillShown() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let run = try await rig.seedRun()
        try await rig.store.update(run.id) {
            $0.stage = .failed
            $0.failureMessage = "Old failure from last time."
        }
        let model = rig.model(pipeline: FailingRerunPipeline(store: rig.store))
        await model.load()
        model.startRerun()
        await model.rerunTask?.value
        #expect(model.rerunError == "Gemini rejected the request.")
    }

    // MARK: Thinking budget

    @Test func budgetMustBeAWholeNumberInTheModelsRange() {
        let rig = Rig()
        defer { rig.cleanUp() }
        let model = rig.model()

        model.modelID = "gemini-2.5-flash"
        for bad in ["abc", "12.5", "1e3", "24577", "-2", "-1.0"] {
            model.pass1BudgetText = bad
            #expect(model.pass1BudgetError != nil, "\(bad) should be rejected on Flash")
            #expect(model.pass1BudgetText == bad, "the typed text stays visible beside its error")
            #expect(model.currentConfig == nil)
            #expect(!model.validationErrors.isEmpty)
        }
        for good in ["", "-1", "0", "1", "24576", " 2048 "] {
            model.pass1BudgetText = good
            #expect(model.pass1BudgetError == nil, "\(good) should be accepted on Flash")
            #expect(model.currentConfig != nil)
        }
        model.pass1BudgetText = "2048"
        #expect(model.currentConfig?.pass1Thinking == .budget(2048))
        model.pass1BudgetText = ""
        #expect(model.currentConfig?.pass1Thinking == .unset)

        // Flash-Lite and unrecognised 2.5 models take the same 0 to 24576.
        model.modelID = "gemini-2.5-flash-lite"
        for (text, ok) in [("0", true), ("24576", true), ("-1", true), ("24577", false)] {
            model.pass2BudgetText = text
            #expect((model.pass2BudgetError == nil) == ok, "flash-lite \(text)")
        }

        // Pro cannot switch thinking off: -1 or 128 to 32768.
        model.modelID = "gemini-2.5-pro"
        for (text, ok) in [("0", false), ("127", false), ("128", true), ("32768", true), ("32769", false), ("-1", true)] {
            model.pass1BudgetText = text
            #expect((model.pass1BudgetError == nil) == ok, "pro \(text)")
        }
        #expect(ThinkingChoices.budgetRange(modelID: "gemini-2.5-pro") == 128...32768)
        #expect(ThinkingChoices.budgetRange(modelID: "gemini-2.5-flash") == 0...24576)

        // Budgets only apply to 2.5: another family shows no budget error whatever the text holds.
        model.modelID = "gemini-4-hydrogen"
        #expect(model.pass1BudgetError == nil)
        #expect(model.currentConfig != nil)
    }

    @Test func savedSettingsThatTheScreenCannotShowAreNormalisedOnLoad() {
        let rig = Rig()
        defer { rig.cleanUp() }
        // "Default" on Gemini 4 has no picker tag; a level on an unknown model must not be sent.
        rig.configStore.save(GeminiRunConfig(
            modelID: "gemini-4-hydrogen", pass1Thinking: .unset, pass2Thinking: .level(.high)))
        let gemini4 = rig.model()
        #expect(gemini4.pass1Thinking == .level(.medium))
        #expect(gemini4.pass2Thinking == .level(.high))

        rig.configStore.save(GeminiRunConfig(
            modelID: "mystery-model", pass1Thinking: .level(.high), pass2Thinking: .level(.low)))
        let unknown = rig.model()
        #expect(unknown.pass1Thinking == .unset)
        #expect(unknown.pass2Thinking == .unset)
        #expect(unknown.currentConfig?.pass1Thinking == .unset)

        rig.configStore.save(GeminiRunConfig(modelID: "gemini-2.5-flash", pass1Thinking: .budget(4096)))
        #expect(rig.model().pass1BudgetText == "4096")
    }

    // MARK: Instruction and reset

    @Test func emptySystemInstructionIsAnErrorAndIsNeverSavedOrRun() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        _ = try await rig.seedRun()
        let model = rig.model()
        await model.load()
        model.systemInstruction = "Be brief."
        #expect(rig.configStore.runConfig().systemInstruction == "Be brief.")

        for empty in ["", "   ", "\n\t \n"] {
            model.systemInstruction = empty
            #expect(model.instructionError != nil, "\(empty.debugDescription) should be rejected")
            #expect(model.currentConfig == nil)
            #expect(!model.canRerun)
            #expect(rig.configStore.runConfig().systemInstruction == "Be brief.", "the last valid config stays saved")
        }
        model.startRerun()
        #expect(!model.isRerunning)
        #expect(await rig.pipeline.reruns.isEmpty)

        model.systemInstruction = "Be brief again."
        #expect(model.instructionError == nil)
        #expect(model.canRerun)
    }

    @Test func resetAllSettingsRestoresDefaultsAndForgetsTheSavedConfig() {
        let rig = Rig()
        defer { rig.cleanUp() }
        rig.configStore.save(GeminiRunConfig(
            modelID: "gemini-2.5-pro", fps: 3, pass1Thinking: .budget(256), pass2Thinking: .unset,
            temperature: 0.4, mediaResolution: .high, pass2Concurrency: 5, systemInstruction: "Custom"))
        let model = rig.model()
        #expect(model.modelID == "gemini-2.5-pro")
        #expect(model.pass1BudgetText == "256")

        model.resetAllSettings()

        let defaults = GeminiRunConfig()
        #expect(model.modelID == defaults.modelID)
        #expect(model.systemInstruction == defaults.systemInstruction)
        #expect(model.fpsText == "1.0")
        #expect(model.pass1Thinking == defaults.pass1Thinking)
        #expect(model.pass2Thinking == defaults.pass2Thinking)
        #expect(model.pass1BudgetText.isEmpty && model.pass2BudgetText.isEmpty)
        #expect(!model.temperatureEnabled)
        #expect(model.mediaResolution == nil)
        #expect(model.pass2Concurrency == defaults.pass2Concurrency)
        #expect(model.currentConfig == defaults)
        #expect(model.validationErrors.isEmpty)
        #expect(rig.defaults.data(forKey: PlaygroundConfigStore.key) == nil, "nothing half-applied was saved")
        #expect(rig.configStore.runConfig() == defaults)

        // Editing after a reset saves again.
        model.fpsText = "2"
        #expect(rig.configStore.runConfig().fps == 2)
    }

    @Test func anEditedReportIsFlaggedBeforeARerun() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let run = try await rig.seedRun()
        let model = rig.model()
        await model.load()
        #expect(!model.hasEdits)
        let state = try await rig.store.state(for: run.id)
        try await rig.store.saveEdits(
            ReportEdits(updatedAt: .now, overrides: [FindingOverride(findingID: "f1", removed: true)]),
            revision: state.revision, run: run.id)
        await model.load()
        #expect(model.hasEdits)
    }

    @Test func editsOnTheShownOlderReportAreStillFlagged() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let run = try await rig.seedRun()
        let shown = try await rig.store.beginRevision(for: run.id, config: GeminiRunConfig())
        try await rig.store.write(Data("{}".utf8), .report(shown), run: run.id)
        try await rig.store.saveEdits(
            ReportEdits(updatedAt: .now, overrides: [FindingOverride(findingID: "f1", removed: true)]),
            revision: shown, run: run.id)
        // A later re-run that never rendered.
        _ = try await rig.store.beginRevision(for: run.id, config: GeminiRunConfig())
        let model = rig.model()
        await model.load()
        #expect(model.hasEdits)
    }

    @Test func playgroundErrorsPassThroughTheKeyRedactor() async throws {
        let key = "plain-looking-secret-0123456789"
        let rig = Rig()
        defer { rig.cleanUp() }
        let run = try await rig.seedRun()
        try await rig.store.update(run.id) { $0.stage = .rendered }
        struct Leaky: GeminiClient {
            let key: String
            func uploadFile(at: URL, mimeType: String, displayName: String) async throws -> GeminiFile {
                throw GeminiError.malformedResponse
            }
            func file(named: String) async throws -> GeminiFile { throw GeminiError.malformedResponse }
            func generate(model: String, body: Data) async throws -> GeminiResponse { throw GeminiError.malformedResponse }
            func listModels() async throws -> [String] { throw LeakError(text: "denied for \(key)") }
        }
        struct LeakError: LocalizedError {
            let text: String
            var errorDescription: String? { text }
        }
        let model = PlaygroundViewModel(
            store: rig.store, pipeline: rig.pipeline, client: Leaky(key: key), configStore: rig.configStore,
            redactor: TextRedactor(secrets: [key]))
        await model.listModels()
        let shown = try #require(model.modelListError)
        #expect(!shown.contains(key), "\(shown)")
    }

    // MARK: Races

    /// Selecting run B while run A is still loading must leave B's result on screen.
    @Test func slowResultOfAnEarlierSelectionIsDropped() async throws {
        let rig = Rig()
        defer { rig.cleanUp() }
        let runA = try await rig.seedRun()
        let runB = try await rig.seedRun()
        for (run, component) in [(runA, "Alpha"), (runB, "Bravo")] {
            let revision = try await rig.store.beginRevision(for: run.id, config: GeminiRunConfig())
            var item = finding()
            item.component = component
            let file = try JSONEncoder().encode(Pass1Fixture(rawResponse: "{}", findings: [item]))
            try await rig.store.write(file, .pass1(revision), run: run.id)
        }

        let slow = ParkedRead(run: runA.id)
        let store = HookedStore(base: rig.store, beforeStateReadOf: { await slow.pass(run: $0) })
        let model = PlaygroundViewModel(store: store, pipeline: rig.pipeline, client: nil, configStore: rig.configStore)

        let slowSelect = Task { await model.select(run: runA.id) }
        await slow.waitUntilParked()
        await model.select(run: runB.id)
        #expect(model.lastFindings?.first?.component == "Bravo")

        await slow.release()
        await slowSelect.value
        #expect(model.selectedRunID == runB.id)
        #expect(model.lastFindings?.first?.component == "Bravo", "A's late result must not replace B's")
    }
}

/// The shape of `r<N>/pass1.json` (the package's own type is internal).
private struct Pass1Fixture: Encodable {
    var rawResponse: String
    var findings: [Finding]
    var dropped: [DroppedFinding] = []
}

/// Parks the first read of one run until released.
private actor ParkedRead {
    let run: UUID
    private var parked: CheckedContinuation<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isParked = false
    private var isReleased = false

    init(run: UUID) { self.run = run }

    func pass(run id: UUID) async {
        guard id == run, !isReleased, !isParked else { return }
        isParked = true
        for waiter in waiters { waiter.resume() }
        waiters = []
        await withCheckedContinuation { parked = $0 }
    }

    func waitUntilParked() async {
        if isParked { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        isReleased = true
        parked?.resume()
        parked = nil
    }
}
