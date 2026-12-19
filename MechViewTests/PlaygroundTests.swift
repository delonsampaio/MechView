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

private struct ModelListClient: GeminiClient {
    let result: Result<[String], GeminiError>

    func uploadFile(at: URL, mimeType: String, displayName: String) async throws -> GeminiFile {
        throw GeminiError.malformedResponse
    }

    func file(named: String) async throws -> GeminiFile { throw GeminiError.malformedResponse }

    func generate(model: String, body: Data) async throws -> GeminiResponse { throw GeminiError.malformedResponse }

    func listModels() async throws -> [String] { try result.get() }
}

/// A temp store, a private `UserDefaults` suite and a recording pipeline.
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
    func model(client: (any GeminiClient)? = nil) -> PlaygroundViewModel {
        PlaygroundViewModel(store: store, pipeline: pipeline, client: client, configStore: configStore)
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

        model.modelID = "some-other-model"
        #expect(model.thinkingChoices.levels == [.minimal, .low, .medium, .high, .xhigh])
        #expect(model.thinkingChoices.allowsUnset)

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
        #expect(model.modelListError == GeminiError.unauthorized.errorDescription)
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

/// The shape of `r<N>/pass1.json` (the package's own type is internal).
private struct Pass1Fixture: Encodable {
    var rawResponse: String
    var findings: [Finding]
    var dropped: [DroppedFinding] = []
}
