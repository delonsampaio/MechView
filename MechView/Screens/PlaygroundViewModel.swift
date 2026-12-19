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

/// Reads `decimal` text typed on any keyboard: "1.5" or "1,5". Rejects empty text, NaN and infinity.
enum DecimalInput {
    static func parse(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(trimmed), value.isFinite else { return nil }
        return value
    }
}

/// The parts of `r<N>/pass1.json` the Playground shows (the package's own file type is internal).
private struct Pass1FileContents: Decodable {
    var rawResponse: String?
    var findings: [Finding]
    var dropped: [DroppedFinding]?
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

    // Every change saves the settings while they are valid (`settingsChanged`), so closing the sheet
    // in any way loses nothing valid. Invalid settings are never saved: the last valid config stays.
    var systemInstruction: String { didSet { settingsChanged() } }
    var modelID: String {
        didSet {
            if modelID != oldValue { normalizeThinking() }
            settingsChanged()
        }
    }
    var fpsText: String { didSet { settingsChanged() } }
    var pass1Thinking: ThinkingConfig { didSet { settingsChanged() } }
    var pass2Thinking: ThinkingConfig { didSet { settingsChanged() } }
    var temperatureEnabled: Bool {
        didSet {
            if temperatureEnabled, temperatureText.isEmpty { temperatureText = "1.0" }
            settingsChanged()
        }
    }
    var temperatureText: String { didSet { settingsChanged() } }
    var mediaResolution: MediaResolution? { didSet { settingsChanged() } }
    var pass2Concurrency: Int { didSet { settingsChanged() } }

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

    @ObservationIgnored private var lastResultGeneration = 0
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

    private var parsedFPS: Double? { DecimalInput.parse(fpsText) }

    /// Model ids go into the request URL path, so only `[A-Za-z0-9._-]` is allowed.
    var modelIDError: String? {
        let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else {
            return "Model ID must use only letters, digits, dots, dashes and underscores."
        }
        return nil
    }

    var fpsError: String? {
        guard let fps = parsedFPS, fps > 0, fps <= 24 else {
            return "Frames per second must be a number above 0 and at most 24."
        }
        return nil
    }

    var temperatureError: String? {
        guard temperatureEnabled else { return nil }
        guard let value = DecimalInput.parse(temperatureText), value >= 0, value <= 2 else {
            return "Temperature must be a number from 0 to 2."
        }
        return nil
    }

    /// A thinking or concurrency setting the model does not accept, from `GeminiRunConfig.validate()`.
    var thinkingError: String? {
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

    var validationErrors: [String] { [modelIDError, fpsError, temperatureError, thinkingError].compactMap { $0 } }

    /// The settings on screen as a `Sendable` value, or `nil` while any of them is invalid.
    var currentConfig: GeminiRunConfig? {
        guard validationErrors.isEmpty, let fps = parsedFPS else { return nil }
        let temperature = temperatureEnabled ? DecimalInput.parse(temperatureText) : nil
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

    private func settingsChanged() { save() }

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

    /// Shows the selected run's newest Pass 1 result. Every `await` here can overlap another
    /// selection, so a result is applied only if this call is still the latest and the run is still
    /// the selected one; otherwise it is dropped.
    private func loadLastResult() async {
        lastResultGeneration += 1
        let generation = lastResultGeneration
        lastRevision = nil
        lastFindings = nil
        lastDroppedCount = 0
        lastRawResponse = nil
        lastCall = nil
        func isCurrent(_ run: UUID) -> Bool { generation == lastResultGeneration && selectedRunID == run }

        guard let run = selectedRunID,
              let state = try? await store.state(for: run), isCurrent(run),
              let revision = await latestPass1Revision(of: state), isCurrent(run) else { return }
        let pass1Data = try? await store.read(.pass1(revision), run: run)
        let callData = try? await store.read(.pass1Call(revision), run: run)
        guard isCurrent(run) else { return }

        lastRevision = revision
        if let pass1Data, let file = try? JSONDecoder().decode(Pass1FileContents.self, from: pass1Data) {
            lastFindings = file.findings
            lastDroppedCount = file.dropped?.count ?? 0
            lastRawResponse = file.rawResponse.map { Redactor.redact(text: $0) }
        }
        if let callData, let log = try? JSONDecoder().decode(CallLog.self, from: callData) {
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
        let store = store
        rerunTask = Task.detached { [weak self] in
            let before = try? await store.state(for: run)
            let stream = await pipeline.updates()
            let watcher = Task { [weak self] in
                for await state in stream where state.id == run {
                    await self?.showProgress(state)
                }
            }
            await pipeline.rerunPass1(run: run, config: config)
            watcher.cancel()
            await self?.finishRerun(run: run, before: before)
        }
    }

    private func showProgress(_ state: RunState) {
        guard isRerunning, state.stage != .failed else { return }
        rerunStatus = RunViewModel.statusText(for: state.stage)
    }

    private func finishRerun(run: UUID, before: RunState?) async {
        if let state = try? await store.state(for: run) {
            if let before, before.revision == state.revision, before.stage == state.stage {
                // A real re-run always starts a new revision. The pipeline ignores a request while it
                // is already driving this run, so the old failure must not pass as this run's result.
                rerunError = "This run is busy; try again when it finishes."
            } else if state.stage == .failed {
                let message = state.failureMessage ?? ""
                rerunError = Redactor.redact(text: message.isEmpty ? "The re-run failed." : message)
            }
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
