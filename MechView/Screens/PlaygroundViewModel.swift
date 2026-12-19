import Foundation
import MechViewKit
import Observation

/// Which thinking settings a model family accepts (SPEC section 6.2). The Playground only offers these.
struct ThinkingChoices: Equatable {
    var levels: [ThinkingLevel]
    /// Gemini 2.5 takes a token budget instead of a level.
    var usesBudget: Bool
    /// "Model default" (no thinking field) is offered.
    var allowsUnset: Bool

    init(family: ModelFamily) {
        switch family {
        case .gemini4:
            levels = [.low, .medium, .high, .xhigh]
            usesBudget = false
            allowsUnset = false
        case .gemini3:
            levels = [.minimal, .low, .medium, .high]
            usesBudget = false
            allowsUnset = false
        case .gemini25:
            levels = []
            usesBudget = true
            allowsUnset = true
        case .unknown:
            levels = [.minimal, .low, .medium, .high, .xhigh]
            usesBudget = false
            allowsUnset = true
        }
    }

    func accepts(_ thinking: ThinkingConfig) -> Bool {
        switch thinking {
        case .level(let level): levels.contains(level)
        case .budget: usesBudget
        case .unset: allowsUnset
        }
    }

    /// `preferred` when valid, otherwise the nearest sensible choice.
    func valid(_ thinking: ThinkingConfig, preferred: ThinkingLevel) -> ThinkingConfig {
        if accepts(thinking) { return thinking }
        if levels.contains(preferred) { return .level(preferred) }
        if allowsUnset { return .unset }
        return levels.first.map { .level($0) } ?? .unset
    }
}

/// A run the Playground can re-run Pass 1 on.
struct PlaygroundRun: Identifiable, Equatable {
    let id: UUID
    let title: String
}

/// The last Pass 1 request as the screen shows it. Everything here has been through `Redactor`.
struct PlaygroundCall: Equatable {
    let method: String
    let path: String
    let statusCode: Int
    let durationText: String
    let headers: String
    let requestBody: String
}

@MainActor @Observable
final class PlaygroundViewModel {
    // MARK: Editable settings

    var systemInstruction: String
    var modelID: String {
        didSet { if modelID != oldValue { normalizeThinking() } }
    }
    var fpsText: String
    var pass1Thinking: ThinkingConfig
    var pass2Thinking: ThinkingConfig
    var temperatureEnabled: Bool {
        didSet { if temperatureEnabled, temperatureText.isEmpty { temperatureText = "1.0" } }
    }
    var temperatureText: String
    var mediaResolution: MediaResolution?
    var pass2Concurrency: Int

    // MARK: Models

    private(set) var models: [String] = []
    private(set) var modelListError: String?
    private(set) var isListingModels = false

    // MARK: Re-run

    private(set) var runs: [PlaygroundRun] = []
    private(set) var selectedRunID: UUID?
    private(set) var isRerunning = false
    private(set) var rerunStatus: String?
    private(set) var rerunError: String?
    /// The detached task that drives a re-run. Tests await it.
    @ObservationIgnored private(set) var rerunTask: Task<Void, Never>?

    // MARK: Last result

    private(set) var lastRevision: Int?
    private(set) var lastFindings: [Finding]?
    private(set) var lastDroppedCount = 0
    private(set) var lastRawResponse: String?
    private(set) var lastCall: PlaygroundCall?

    @ObservationIgnored private let store: any InspectionStore
    @ObservationIgnored private let pipeline: any PipelineControlling
    @ObservationIgnored private let client: (any GeminiClient)?
    @ObservationIgnored private let configStore: PlaygroundConfigStore
    /// Not editable here (an M4 hook); carried through unchanged.
    @ObservationIgnored private let tools: [JSONValue]

    init(
        store: any InspectionStore,
        pipeline: any PipelineControlling,
        client: (any GeminiClient)?,
        configStore: PlaygroundConfigStore
    ) {
        self.store = store
        self.pipeline = pipeline
        self.client = client
        self.configStore = configStore
        let config = configStore.runConfig()
        systemInstruction = config.systemInstruction
        modelID = config.modelID
        fpsText = String(config.fps)
        pass1Thinking = config.pass1Thinking
        pass2Thinking = config.pass2Thinking
        temperatureEnabled = config.temperature != nil
        temperatureText = config.temperature.map { String($0) } ?? ""
        mediaResolution = config.mediaResolution
        pass2Concurrency = config.pass2Concurrency
        tools = config.tools
    }

    // MARK: Thinking

    var thinkingChoices: ThinkingChoices { ThinkingChoices(family: ModelFamily(modelID: modelID)) }

    /// The token budget as text (Gemini 2.5). Empty means the model default.
    var pass1BudgetText: String {
        get { Self.budgetText(pass1Thinking) }
        set { pass1Thinking = Self.budget(from: newValue) }
    }

    var pass2BudgetText: String {
        get { Self.budgetText(pass2Thinking) }
        set { pass2Thinking = Self.budget(from: newValue) }
    }

    private func normalizeThinking() {
        let choices = thinkingChoices
        pass1Thinking = choices.valid(pass1Thinking, preferred: .medium)
        pass2Thinking = choices.valid(pass2Thinking, preferred: .low)
    }

    private static func budgetText(_ thinking: ThinkingConfig) -> String {
        if case .budget(let tokens) = thinking { return String(tokens) }
        return ""
    }

    private static func budget(from text: String) -> ThinkingConfig {
        Int(text.trimmingCharacters(in: .whitespaces)).map { .budget($0) } ?? .unset
    }

    // MARK: Validation

    private var parsedFPS: Double? { Double(fpsText.trimmingCharacters(in: .whitespaces)) }

    var fpsError: String? {
        guard let fps = parsedFPS, fps.isFinite, fps > 0, fps <= 24 else {
            return "Frames per second must be a number above 0 and at most 24."
        }
        return nil
    }

    var temperatureError: String? {
        guard temperatureEnabled else { return nil }
        guard let value = Double(temperatureText.trimmingCharacters(in: .whitespaces)),
              value.isFinite, value >= 0, value <= 2 else {
            return "Temperature must be a number from 0 to 2."
        }
        return nil
    }

    /// Problems with the thinking or concurrency settings, from `GeminiRunConfig.validate()`.
    private var configError: String? {
        guard fpsError == nil else { return nil }  // shown on its own line
        let probe = GeminiRunConfig(
            modelID: modelID, fps: parsedFPS ?? 1, pass1Thinking: pass1Thinking, pass2Thinking: pass2Thinking,
            pass2Concurrency: pass2Concurrency)
        do {
            try probe.validate()
            return nil
        } catch {
            return String(describing: error)
        }
    }

    var validationErrors: [String] { [fpsError, temperatureError, configError].compactMap { $0 } }

    /// The settings on screen as a `Sendable` value, or `nil` while any of them is invalid.
    var currentConfig: GeminiRunConfig? {
        guard validationErrors.isEmpty, let fps = parsedFPS else { return nil }
        let temperature = temperatureEnabled ? Double(temperatureText.trimmingCharacters(in: .whitespaces)) : nil
        return GeminiRunConfig(
            modelID: modelID.trimmingCharacters(in: .whitespacesAndNewlines),
            fps: fps,
            pass1Thinking: pass1Thinking,
            pass2Thinking: pass2Thinking,
            temperature: temperature,
            mediaResolution: mediaResolution,
            pass2Concurrency: pass2Concurrency,
            systemInstruction: systemInstruction,
            tools: tools)
    }

    var canRerun: Bool { currentConfig != nil && selectedRunID != nil && !isRerunning }

    // MARK: Editing actions

    func resetInstruction() {
        systemInstruction = DefaultSystemInstruction.text
    }

    func incrementFPS() { stepFPS(by: 0.5) }
    func decrementFPS() { stepFPS(by: -0.5) }

    private func stepFPS(by delta: Double) {
        let current = fpsError == nil ? (parsedFPS ?? 1) : 1
        fpsText = String(min(24, max(0.5, current + delta)))
    }

    /// Saves the settings on screen. Does nothing while they are invalid.
    func save() {
        if let config = currentConfig { configStore.save(config) }
    }

    // MARK: Model list

    var canListModels: Bool { client != nil && !isListingModels }

    func listModels() async {
        guard let client, !isListingModels else { return }
        isListingModels = true
        modelListError = nil
        defer { isListingModels = false }
        do {
            models = try await client.listModels()
        } catch {
            models = []
            modelListError = Self.readable(error)
        }
    }

    func selectModel(_ id: String) {
        modelID = id
    }

    // MARK: Runs and results

    /// Lists the runs that can be re-run and shows the selected run's last result.
    func load() async {
        let states = (try? await store.listRuns()) ?? []
        var choices: [PlaygroundRun] = []
        for state in states {
            let hasPass1 = await latestPass1Revision(of: state) != nil
            if state.upload != nil || hasPass1 {
                choices.append(PlaygroundRun(id: state.id, title: Self.title(of: state)))
            }
        }
        runs = choices
        if selectedRunID == nil || !choices.contains(where: { $0.id == selectedRunID }) {
            selectedRunID = choices.first?.id
        }
        await loadLastResult()
    }

    func select(run: UUID) async {
        selectedRunID = run
        await loadLastResult()
    }

    private func latestPass1Revision(of state: RunState) async -> Int? {
        var revision = state.revision
        while revision >= 1 {
            if (try? await store.read(.pass1(revision), run: state.id)) != nil { return revision }
            revision -= 1
        }
        return nil
    }

    private static func title(of state: RunState) -> String {
        var title = state.createdAt.formatted(date: .abbreviated, time: .shortened)
        if let count = state.findingCount { title += " \u{00B7} \(count) finding\(count == 1 ? "" : "s")" }
        return title
    }

    private func loadLastResult() async {
        lastRevision = nil
        lastFindings = nil
        lastDroppedCount = 0
        lastRawResponse = nil
        lastCall = nil
        guard let run = selectedRunID,
              let state = try? await store.state(for: run),
              let revision = await latestPass1Revision(of: state) else { return }
        lastRevision = revision

        if let data = try? await store.read(.pass1(revision), run: run) {
            if let decoded = try? Pass1Decoder.decode(data) {
                lastFindings = decoded.findings
                lastDroppedCount = decoded.dropped.count
            }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let raw = json["rawResponse"] as? String {
                lastRawResponse = Redactor.redact(text: raw)
            }
        }
        if let data = try? await store.read(.pass1Call(revision), run: run),
           let log = try? JSONDecoder().decode(CallLog.self, from: data) {
            lastCall = Self.display(log)
        }
    }

    private static func display(_ log: CallLog) -> PlaygroundCall {
        let headers = Redactor.redact(headers: log.redactedHeaders)
            .sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)" }
            .joined(separator: "\n")
        return PlaygroundCall(
            method: log.method,
            path: Redactor.redact(text: log.path),
            statusCode: log.statusCode,
            durationText: String(format: "%.1f s", log.durationSeconds),
            headers: Redactor.redact(text: headers),
            requestBody: Redactor.redact(text: prettyPrinted(log.requestBody)))
    }

    private static func prettyPrinted(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(
                withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: pretty, encoding: .utf8) else {
            return String(decoding: data, as: UTF8.self)
        }
        return text
    }

    // MARK: Re-run

    /// Saves the settings on screen and re-runs Pass 1 on the selected run with them. The pipeline
    /// task is detached, so closing the Playground never cancels it.
    func startRerun() {
        guard canRerun, let config = currentConfig, let run = selectedRunID else { return }
        configStore.save(config)
        isRerunning = true
        rerunError = nil
        rerunStatus = "Starting\u{2026}"
        let pipeline = pipeline
        rerunTask = Task.detached { [weak self] in
            let stream = await pipeline.updates()
            let watcher = Task { [weak self] in
                for await state in stream where state.id == run {
                    await self?.showProgress(state)
                }
            }
            await pipeline.rerunPass1(run: run, config: config)
            watcher.cancel()
            await self?.finishRerun(run: run)
        }
    }

    private func showProgress(_ state: RunState) {
        guard isRerunning, state.stage != .failed else { return }
        rerunStatus = RunViewModel.statusText(for: state.stage)
    }

    private func finishRerun(run: UUID) async {
        if let state = try? await store.state(for: run), state.stage == .failed {
            let message = state.failureMessage ?? ""
            rerunError = Redactor.redact(text: message.isEmpty ? "The re-run failed." : message)
        }
        isRerunning = false
        rerunStatus = nil
        await load()
    }

    private static func readable(_ error: any Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return Redactor.redact(text: text)
    }
}
