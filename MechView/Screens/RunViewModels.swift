import Foundation
import MechViewKit
import Observation

// MARK: - Navigation

/// Typed destinations of the root `NavigationStack`.
enum Route: Hashable {
    case processing(UUID)
    case report(UUID)
}

// MARK: - Shared report lookup

extension InspectionStore {
    /// The newest revision (from the run's current one down to 1) that has a `report.json`.
    /// Mirrors `ReportPipeline.report(for:)`, which falls back the same way.
    func latestReportRevision(for state: RunState) async -> Int? {
        var revision = state.revision
        while revision >= 1 {
            if let data = try? await read(.report(revision), run: state.id), !data.isEmpty { return revision }
            revision -= 1
        }
        return nil
    }
}

// MARK: - Home

enum RunRowStatus: Equatable {
    case processing, failed
    /// Failed in Pass 2 but a report exists (some arrows missing).
    case partial
    case ready
}

struct HomeRow: Identifiable, Equatable {
    let state: RunState
    /// A report file exists for the run, so it can be viewed whatever its stage says
    /// (a rerun drops the stage back while the old report is still there).
    let hasReport: Bool

    var id: UUID { state.id }
    var findingCount: Int? { state.findingCount }
    var worstSeverity: Severity? { state.worstSeverity }

    var status: RunRowStatus {
        if state.stage == .rendered { return .ready }
        if hasReport { return state.stage == .failed ? .partial : .ready }
        return state.stage == .failed ? .failed : .processing
    }

    /// Ready runs open the report; everything else opens the Processing screen.
    var route: Route { status == .ready ? .report(id) : .processing(id) }
}

enum ImportOutcome: Equatable {
    case started(UUID)
    /// Longer than three minutes: the view asks, then calls `confirmPendingImport` or `cancelPendingImport`.
    case needsConfirmation
    /// Refused up front; `errorMessage` holds the same text.
    case rejected(String)
    case failed(String)
}

@MainActor @Observable
final class HomeViewModel {
    private(set) var rows: [HomeRow] = []
    var errorMessage: String?
    /// `nil` when a usable key was found; otherwise the banner text.
    let keyProblem: String?
    var canImport: Bool { keyProblem == nil }
    var pendingLongImport: Bool { pending != nil }
    /// The detached task that runs the pipeline for the newest import. Tests await it.
    private(set) var pipelineStartTask: Task<Void, Never>?

    /// A long clip waiting for the user's decision. Whoever holds it owns its temp copy.
    struct PendingImport: Sendable {
        let url: URL
        let durationSeconds: Double
    }
    private var pending: PendingImport?

    @ObservationIgnored private let store: any InspectionStore
    @ObservationIgnored private let pipeline: any PipelineControlling
    @ObservationIgnored private let configProvider: any RunConfigProviding
    @ObservationIgnored private let durationLoader: @Sendable (URL) async throws -> Double
    @ObservationIgnored private let freeBytes: @Sendable () -> Int64

    init(
        store: any InspectionStore,
        pipeline: any PipelineControlling,
        configProvider: any RunConfigProviding,
        keyProblem: String?,
        durationLoader: @escaping @Sendable (URL) async throws -> Double = { try await VideoFile.loadDuration(of: $0) },
        freeBytes: @escaping @Sendable () -> Int64 = HomeViewModel.availableDiskBytes
    ) {
        self.store = store
        self.pipeline = pipeline
        self.configProvider = configProvider
        self.keyProblem = keyProblem
        self.durationLoader = durationLoader
        self.freeBytes = freeBytes
    }

    // MARK: List

    func refresh() async {
        do {
            let states = try await store.listRuns()
            var loaded: [HomeRow] = []
            for state in states {
                let hasReport = await store.latestReportRevision(for: state) != nil
                loaded.append(HomeRow(state: state, hasReport: hasReport))
            }
            rows = loaded
        } catch {
            errorMessage = "Couldn't load your inspections."
        }
    }

    /// Loads the list, then keeps it current as runs change. Subscribes first so no change is missed.
    func observe() async {
        let stream = await pipeline.updates()
        await refresh()
        for await _ in stream {
            await refresh()
        }
    }

    // MARK: Import

    /// Checks the picked video and, if it passes, creates a run and starts the pipeline.
    /// `url` is the picker's temp copy: it is deleted on every path except `.needsConfirmation`,
    /// where it is kept until the user decides.
    func importVideo(_ url: URL) async -> ImportOutcome {
        discardPending()
        guard let keyProblem else { return await check(url) }
        return reject(keyProblem, deleting: url)
    }

    /// Takes the waiting import out of the model, synchronously. The confirmation dialog resets its
    /// binding (which calls `cancelPendingImport`) in the same pass as the button action, so the
    /// button must claim the import before it starts any async work. After a claim,
    /// `cancelPendingImport` has nothing left to delete and the claimant owns the temp copy.
    func claimPendingImport() -> PendingImport? {
        defer { pending = nil }
        return pending
    }

    /// Imports a claimed long clip. Deletes its temp copy on every path.
    func runConfirmedImport(_ claimed: PendingImport) async -> ImportOutcome {
        await createRunAndStart(claimed.url, durationSeconds: claimed.durationSeconds)
    }

    /// Deletes the temp copy of an import still waiting (Cancel, or the dialog being dismissed).
    func cancelPendingImport() {
        discardPending()
    }

    private func check(_ url: URL) async -> ImportOutcome {
        let duration: Double
        do {
            duration = try await durationLoader(url)
        } catch {
            removeFile(url)
            let message = "That video couldn't be read. Pick a different one."
            errorMessage = message
            return .failed(message)
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        switch ImportPolicy.check(durationSeconds: duration, fileBytes: bytes, freeBytes: freeBytes()) {
        case .tooShort:
            return reject("That video is too short. Record at least a few seconds of the walkaround.", deleting: url)
        case .notEnoughSpace:
            return reject("Not enough free space to import this video. Free up storage and try again.", deleting: url)
        case .longWarning:
            pending = PendingImport(url: url, durationSeconds: duration)
            return .needsConfirmation
        case .ok:
            return await createRunAndStart(url, durationSeconds: duration)
        }
    }

    private func createRunAndStart(_ url: URL, durationSeconds: Double) async -> ImportOutcome {
        defer { removeFile(url) }
        do {
            let run = try await store.createRun(copying: url, durationSeconds: durationSeconds)
            let config = configProvider.runConfig()
            let pipeline = pipeline
            // Detached so leaving this screen never cancels the run.
            pipelineStartTask = Task.detached { await pipeline.start(run: run.id, config: config) }
            await refresh()
            return .started(run.id)
        } catch {
            let message = "The video couldn't be saved. Check the free space and try again."
            errorMessage = message
            return .failed(message)
        }
    }

    private func reject(_ message: String, deleting url: URL) -> ImportOutcome {
        removeFile(url)
        errorMessage = message
        return .rejected(message)
    }

    private func discardPending() {
        if let pending { removeFile(pending.url) }
        pending = nil
    }

    private func removeFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    nonisolated static func availableDiskBytes() -> Int64 {
        let values = try? URL.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        // If the system cannot say, do not block the import on a guess.
        return values?.volumeAvailableCapacityForImportantUsage ?? Int64.max
    }
}

// MARK: - Processing

struct ProgressStep: Identifiable, Equatable {
    enum Status: Equatable { case done, current, pending, failed }
    let title: String
    let status: Status
    var id: String { title }
}

@MainActor @Observable
final class RunViewModel {
    let runID: UUID
    private(set) var state: RunState?
    private(set) var loadError: String?
    private(set) var isRetrying = false
    private var hasReport = false
    private var isScreenVisible = false

    @ObservationIgnored private let store: any InspectionStore
    @ObservationIgnored private let pipeline: any PipelineControlling
    @ObservationIgnored private let configProvider: any RunConfigProviding
    @ObservationIgnored private let idleTimer: any IdleTimerControlling
    /// A resume started by `observe()` for a run nothing is driving (the app was killed mid-run).
    @ObservationIgnored private(set) var resumeTask: Task<Void, Never>?

    init(
        runID: UUID,
        store: any InspectionStore,
        pipeline: any PipelineControlling,
        configProvider: any RunConfigProviding,
        idleTimer: any IdleTimerControlling
    ) {
        self.runID = runID
        self.store = store
        self.pipeline = pipeline
        self.configProvider = configProvider
        self.idleTimer = idleTimer
    }

    // MARK: Derived state

    enum HeaderState: Equatable { case working, failed, done }

    /// What the header shows. A retry under way is `.working`, never the old failure.
    var headerState: HeaderState {
        if isRetrying { return .working }
        switch stage {
        case .failed: return .failed
        case .rendered: return .done
        default: return .working
        }
    }

    var stage: RunStage? { state?.stage }
    var isFinished: Bool { stage == .rendered }
    /// Work is in progress: not done and not failed.
    var isActive: Bool {
        guard let stage else { return false }
        return stage != .rendered && stage != .failed
    }

    var statusText: String {
        if isRetrying { return "Retrying\u{2026}" }
        guard let stage else { return "Saving video\u{2026}" }
        return Self.statusText(for: stage)
    }

    /// `stage` is the last stage that finished, so the text names the work now under way.
    static func statusText(for stage: RunStage) -> String {
        switch stage {
        case .saved: "Compressing\u{2026}"
        case .compressed, .uploading: "Uploading\u{2026}"
        case .uploaded: "Analyzing the video\u{2026}"
        case .pass1Done: "Finding the defects\u{2026}"
        case .pass2Done: "Drawing callouts\u{2026}"
        case .rendered: "Done"
        case .failed: "Something went wrong"
        }
    }

    /// The readable failure, while the run is failed and no retry is under way.
    var failureMessage: String? {
        guard stage == .failed, !isRetrying else { return nil }
        let message = state?.failureMessage ?? ""
        return message.isEmpty ? "Something went wrong. Try again." : message
    }

    var canRetry: Bool { failureMessage != nil }
    /// Failed in Pass 2, but a report exists.
    var isPartial: Bool { canRetry && hasReport }
    var canOpenReport: Bool { isPartial }
    let partialMessage = "Some arrows couldn't be placed."

    var steps: [ProgressStep] {
        let titles = ["Prepare video", "Upload", "Analyze video", "Find defects", "Draw callouts"]
        let failedIndex = stage == .failed ? Self.stepIndex(failedStage: state?.failedStage) : nil
        let current = Self.stepIndex(completed: stage)
        return titles.enumerated().map { index, title in
            let status: ProgressStep.Status
            if let failedIndex {
                status = index < failedIndex ? .done : (index == failedIndex ? .failed : .pending)
            } else {
                status = index < current ? .done : (index == current ? .current : .pending)
            }
            return ProgressStep(title: title, status: status)
        }
    }

    private static func stepIndex(completed stage: RunStage?) -> Int {
        switch stage {
        case nil, .saved, .failed: 0
        case .compressed, .uploading: 1
        case .uploaded: 2
        case .pass1Done: 3
        case .pass2Done: 4
        case .rendered: 5
        }
    }

    private static func stepIndex(failedStage: RunStage?) -> Int {
        switch failedStage {
        case .uploading: 1
        case .uploaded, .pass1Done: 2
        case .pass2Done: 3
        case .rendered: 4
        default: 0
        }
    }

    // MARK: Lifecycle

    /// Subscribes to updates FIRST, then reads the stored state: the pipeline never replays the
    /// current state, so a change between the two would be lost the other way round. Runs until
    /// the stream ends or the task is cancelled.
    func observe() async {
        let stream = await pipeline.updates()
        await loadStoredState()
        resumeIfNothingIsDriving()
        for await update in stream where update.id == runID {
            await apply(update)
        }
    }

    func screenAppeared() {
        isScreenVisible = true
        updateIdleTimer()
    }

    func screenDisappeared() {
        isScreenVisible = false
        updateIdleTimer()
    }

    /// Restarts a failed run from its last finished stage.
    func retry() async {
        guard canRetry else { return }
        isRetrying = true
        defer { isRetrying = false }
        await pipeline.start(run: runID, config: configProvider.runConfig())
    }

    // MARK: Private

    private func loadStoredState() async {
        do {
            await apply(try await store.state(for: runID))
            loadError = nil
        } catch {
            loadError = "This inspection could not be opened."
        }
    }

    private func apply(_ newState: RunState) async {
        state = newState
        hasReport = newState.stage == .failed ? await store.latestReportRevision(for: newState) != nil : false
        updateIdleTimer()
    }

    /// A run that is neither done nor failed but has no task (the app was killed) would spin
    /// forever. `start` is ignored by the pipeline when the run already has a task.
    private func resumeIfNothingIsDriving() {
        guard isActive else { return }
        let pipeline = pipeline
        let runID = runID
        let config = configProvider.runConfig()
        resumeTask = Task { await pipeline.start(run: runID, config: config) }
    }

    private func updateIdleTimer() {
        idleTimer.setDisabled(isScreenVisible && isActive)
    }
}

// MARK: - Report

struct ReportCard: Identifiable, Equatable {
    let id: String
    let severity: Severity
    let component: String
    /// `"\u{2014}"` when no measurement was spoken.
    let measuredValueText: String
    let customerSummary: String
    let transcript: String
    let hasArrow: Bool
    /// The annotated image, else the raw frame, else nothing (missing files are tolerated).
    let imageURL: URL?
}

struct ReportSection: Identifiable, Equatable {
    let severity: Severity
    let cards: [ReportCard]
    var id: Severity { severity }
}

struct SeverityCount: Equatable {
    let severity: Severity
    let count: Int
}

enum ReportPhase: Equatable {
    case loading
    case loaded
    case failed(String)
}

@MainActor @Observable
final class ReportViewModel {
    let runID: UUID
    private(set) var phase: ReportPhase = .loading
    private(set) var sections: [ReportSection] = []
    private(set) var counts: [SeverityCount] = Severity.allCases.map { SeverityCount(severity: $0, count: 0) }

    let emptyMessage = "No findings were detected in this video. Check that the mechanic narrated the inspection."
    static let missingValue = "\u{2014}"

    /// A loaded report with no findings. Never true while loading or after an error.
    var isEmpty: Bool { phase == .loaded && sections.isEmpty }

    @ObservationIgnored private let store: any InspectionStore
    @ObservationIgnored private let pipeline: any PipelineControlling

    init(runID: UUID, store: any InspectionStore, pipeline: any PipelineControlling) {
        self.runID = runID
        self.store = store
        self.pipeline = pipeline
    }

    func load() async {
        phase = .loading
        do {
            let report = try await pipeline.report(for: runID)
            let state = try? await store.state(for: runID)
            var revision = state?.revision ?? 0
            if let state, let found = await store.latestReportRevision(for: state) { revision = found }
            build(from: report, revision: revision)
            phase = .loaded
        } catch {
            let text = (error as? LocalizedError)?.errorDescription
            phase = .failed(text ?? "The report could not be opened.")
        }
    }

    private func build(from report: InspectionReport, revision: Int) {
        let cards = report.findings.map { card(for: $0, revision: revision) }
        // Fixed Red, Yellow, Green order; cards keep the report's own order inside each section.
        sections = Severity.allCases.compactMap { severity in
            let matching = cards.filter { $0.severity == severity }
            return matching.isEmpty ? nil : ReportSection(severity: severity, cards: matching)
        }
        counts = Severity.allCases.map { severity in
            SeverityCount(severity: severity, count: cards.filter { $0.severity == severity }.count)
        }
    }

    private func card(for entry: ReportFinding, revision: Int) -> ReportCard {
        let finding = entry.finding
        let measured = finding.measuredValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ReportCard(
            id: finding.id,
            severity: finding.severity,
            component: finding.component,
            measuredValueText: measured.isEmpty ? Self.missingValue : measured,
            customerSummary: finding.customerSummary,
            transcript: finding.techTranscript,
            hasArrow: entry.hasArrow,
            imageURL: imageURL(for: finding.id, revision: revision))
    }

    private func imageURL(for id: String, revision: Int) -> URL? {
        guard revision >= 1 else { return nil }
        let candidates: [RunFile] = [.annotated(revision, id), .frame(revision, id)]
        return candidates
            .map { store.url(for: $0, run: runID) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
