import Foundation
import MechViewKit
import Observation

// MARK: - Navigation

/// Typed destinations of the root `NavigationStack`.
enum Route: Hashable {
    case processing(UUID)
    case report(UUID)
}

enum RootNavigation {
    /// The path after opening a run's report. `route` (the finished Processing screen) is dropped
    /// when it is on top, so Back returns to Home. A report already on top is not pushed again
    /// (double tap on "Open report", or a run finishing while its partial report is open).
    static func pushingReport(_ id: UUID, onto path: [Route], replacing route: Route?) -> [Route] {
        var result = path
        if let route, result.last == route { result.removeLast() }
        if result.last != .report(id) { result.append(.report(id)) }
        return result
    }
}

/// Runs that just finished on the Processing screen: their report starts the automatic VIN search once.
/// A report opened from Home is never in here. A shared object, not view `@State`: the closure that records a
/// finished run and the destination that builds the report must see the same set.
@MainActor
final class FreshRuns {
    private var ids: Set<UUID> = []

    func markFinished(_ id: UUID) { ids.insert(id) }
    func contains(_ id: UUID) -> Bool { ids.contains(id) }
    /// The report took its one search; a later open does not search again.
    func consume(_ id: UUID) { ids.remove(id) }
}

// MARK: - Shared report lookup

extension InspectionStore {
    /// The newest revision (from the run's current one down to 1) that has a `report.json`.
    /// Mirrors `ReportPipeline.report(for:)`, which falls back the same way. Used to load a report's
    /// images; whether a run HAS a report to show is `hasCurrentReport(for:)`.
    func latestReportRevision(for state: RunState) async -> Int? {
        var revision = state.revision
        while revision >= 1 {
            if let data = try? await read(.report(revision), run: state.id), !data.isEmpty { return revision }
            revision -= 1
        }
        return nil
    }

    /// The run's CURRENT revision has a `report.json`. An older revision's report does not count:
    /// a Playground rerun that fails before it renders must not look viewable (or partial) because
    /// of the revision before it.
    func hasCurrentReport(for state: RunState) async -> Bool {
        guard state.revision >= 1,
              let data = try? await read(.report(state.revision), run: state.id) else { return false }
        return !data.isEmpty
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
    /// The CURRENT revision has a report file (only looked up for failed runs: it tells a partial
    /// run, whose Pass 2 failed after the report was written, from one that failed earlier).
    let hasReport: Bool
    /// The car the report is for, when one was added.
    var vehicleName: String?

    /// "2011 BMW X3", or the end of the VIN when NHTSA never confirmed a car.
    static func vehicleName(from record: VehicleRecord) -> String {
        if let info = record.vehicle, info.trusted, let title = VehicleStyle.title(for: info) { return title }
        return "VIN \u{2026}\(record.enteredVIN.suffix(6))"
    }

    var id: UUID { state.id }
    var findingCount: Int? { state.findingCount }
    var worstSeverity: Severity? { state.worstSeverity }

    /// A rerun in progress (its stage dropped back, its report not written yet) is `.processing`,
    /// even though the revision before it has a report.
    var status: RunRowStatus {
        switch state.stage {
        case .rendered: .ready
        case .failed: hasReport ? .partial : .failed
        default: .processing
        }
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

    /// The message when the inspection list cannot be read. It has its own alert title (see `errorTitle`):
    /// it is not about a video.
    static let listLoadMessage = "Couldn't load your inspections. Close and reopen MechView to try again."
    /// The alert's title: neutral for a list-load failure, about the video for everything else.
    var errorTitle: String {
        errorMessage == Self.listLoadMessage ? "Couldn't complete that" : "Can't use that video"
    }
    /// The empty list's hint. With import disabled (the key banner is up) it must not invite one.
    var emptyDescription: String {
        canImport ? "Pick a walkaround video to make a report." : "Fix the setup issue above to start an inspection."
    }
    var pendingLongImport: Bool { pending != nil }
    /// The detached task that runs the pipeline for the newest import. Tests await it.
    private(set) var pipelineStartTask: Task<Void, Never>?

    /// A long clip waiting for the user's decision. Whoever holds it owns its temp copy.
    struct PendingImport: Sendable {
        let url: URL
        let durationSeconds: Double
    }
    private var pending: PendingImport?
    /// A confirmed long import is running (its copy can take a while). The Home screen keeps the
    /// import controls disabled and shows its spinner until it ends.
    private(set) var isImportingConfirmed = false
    @ObservationIgnored private var refreshGeneration = 0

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

    /// Overlapping refreshes (a pipeline update during an import, say) finish in any order; only the
    /// newest one may write `rows`.
    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        do {
            let states = try await store.listRuns()
            var loaded: [HomeRow] = []
            for state in states {
                let hasReport = state.stage == .failed ? await store.hasCurrentReport(for: state) : false
                var name: String?
                if let data = try? await store.read(.vehicle, run: state.id),
                   let record = try? JSONDecoder().decode(VehicleRecord.self, from: data) {
                    name = HomeRow.vehicleName(from: record)
                }
                loaded.append(HomeRow(state: state, hasReport: hasReport, vehicleName: name))
            }
            guard generation == refreshGeneration else { return }
            rows = loaded
        } catch {
            guard generation == refreshGeneration else { return }
            errorMessage = Self.listLoadMessage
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

    /// Imports what the bay camera recorded. The camera keeps `recording` until a run exists, so this works on a
    /// copy. It never asks about a long video (the timer showed it) and leaves messages to the camera screen.
    func importRecording(_ recording: URL) async -> ImportOutcome {
        discardPending()
        if let keyProblem { return .rejected(keyProblem) }
        let copy: URL
        let duration: Double
        do {
            copy = try VideoFile.copyToTemporary(recording).url
        } catch {
            return .rejected("There isn't enough free space to analyze this recording. It is kept; free up storage and try again.")
        }
        do {
            duration = try await durationLoader(copy)
        } catch {
            removeFile(copy)
            return .failed("The recording couldn't be read.")
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? NSNumber)?.int64Value ?? 0
        switch ImportPolicy.check(durationSeconds: duration, fileBytes: bytes, freeBytes: freeBytes()) {
        case .tooShort:
            removeFile(copy)
            return .rejected("That recording is too short.")
        case .notEnoughSpace:
            removeFile(copy)
            return .rejected("There isn't enough free space to analyze this recording. It is kept; free up storage and try again.")
        case .longWarning, .ok:
            let outcome = await createRunAndStart(copy, durationSeconds: duration)
            if case .failed = outcome { errorMessage = nil }
            return outcome
        }
    }

    /// Takes the waiting import out of the model, synchronously. The confirmation dialog resets its
    /// binding (which calls `cancelPendingImport`) in the same pass as the button action, so the
    /// button must claim the import before it starts any async work. After a claim,
    /// `cancelPendingImport` has nothing left to delete and the claimant owns the temp copy.
    func claimPendingImport() -> PendingImport? {
        defer { pending = nil }
        if pending != nil { isImportingConfirmed = true }
        return pending
    }

    /// Imports a claimed long clip. Deletes its temp copy on every path.
    func runConfirmedImport(_ claimed: PendingImport) async -> ImportOutcome {
        defer { isImportingConfirmed = false }
        return await createRunAndStart(claimed.url, durationSeconds: claimed.durationSeconds)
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

    /// What VoiceOver says after the title: the icon alone carries this meaning on screen.
    var accessibilityStatus: String {
        switch status {
        case .done: "done"
        case .current: "in progress"
        case .failed: "failed"
        case .pending: "waiting"
        }
    }
}

@MainActor @Observable
final class RunViewModel {
    let runID: UUID
    private(set) var state: RunState?
    private(set) var loadError: String?
    private(set) var isRetrying = false
    private var hasReport = false
    private var isScreenVisible = false
    /// Until the first update that is not older than the stored state (see `observe()`).
    @ObservationIgnored private var isCatchingUp = true

    @ObservationIgnored private let store: any InspectionStore
    @ObservationIgnored private let pipeline: any PipelineControlling
    @ObservationIgnored private let configProvider: any RunConfigProviding
    @ObservationIgnored private let idleTimer: any IdleTimerControlling
    @ObservationIgnored private let redactor: TextRedactor
    /// A resume started by `observe()` for a run nothing is driving (the app was killed mid-run).
    @ObservationIgnored private(set) var resumeTask: Task<Void, Never>?

    init(
        runID: UUID,
        store: any InspectionStore,
        pipeline: any PipelineControlling,
        configProvider: any RunConfigProviding,
        idleTimer: any IdleTimerControlling,
        redactor: TextRedactor = TextRedactor()
    ) {
        self.runID = runID
        self.store = store
        self.pipeline = pipeline
        self.configProvider = configProvider
        self.idleTimer = idleTimer
        self.redactor = redactor
    }

    // MARK: Derived state

    /// `.partial`: the report exists but some arrows are missing (neutral, not an error).
    enum HeaderState: Equatable { case working, failed, partial, done }

    /// A retry has been asked for and the pipeline has not yet moved the run off `.failed`.
    /// From the first non-failed update on, the run's own stage speaks again.
    private var isShowingRetry: Bool { isRetrying && stage == .failed }

    /// What the header shows. A retry under way is `.working`, never the old failure.
    var headerState: HeaderState {
        if isShowingRetry { return .working }
        switch stage {
        case .failed: return isPartial ? .partial : .failed
        case .rendered: return .done
        default: return .working
        }
    }

    var stage: RunStage? { state?.stage }
    var isFinished: Bool { stage == .rendered }
    /// Work is in progress: not done and not failed. A retry under way counts as work, so the
    /// screen stays awake for the whole retried upload.
    var isActive: Bool {
        guard let stage else { return false }
        if stage == .rendered { return false }
        return stage != .failed || isRetrying
    }

    var statusText: String {
        if isShowingRetry { return "Trying again\u{2026}" }
        guard let stage else { return "Saving video\u{2026}" }
        if stage == .failed, isPartial { return partialHeader }
        return Self.statusText(for: stage)
    }

    /// `stage` is the last stage that finished, so the text names the work now under way.
    static func statusText(for stage: RunStage) -> String {
        switch stage {
        case .saved: "Compressing\u{2026}"
        case .compressed, .uploading: "Uploading\u{2026}"
        case .uploaded: "Writing up your notes\u{2026}"
        case .pass1Done: "Locating parts in the frames\u{2026}"
        case .pass2Done: "Drawing arrows\u{2026}"
        case .rendered: "Done"
        case .failed: "Something went wrong"
        }
    }

    /// The readable failure, while the run is failed and no retry is under way.
    var failureMessage: String? {
        guard stage == .failed, !isRetrying else { return nil }
        let message = redactor(state?.failureMessage ?? "")
        return message.isEmpty ? "Something went wrong. Try again." : message
    }

    var canRetry: Bool { failureMessage != nil }
    /// Failed in Pass 2, but a report exists.
    var isPartial: Bool { canRetry && hasReport }
    var canOpenReport: Bool { isPartial }
    /// The header while a report exists but some arrows are missing, and the body under it.
    let partialHeader = "Report ready (some arrows missing)"
    let partialMessage = "You can open the report now, or try again to place the missing arrows."

    /// Shown while a run is working: the upload fails if the app leaves the foreground (a background
    /// upload session is out of scope for M1), and the later steps need the app too. Hidden once the run
    /// is done or has failed.
    static let keepOpenHint = "Keep MechView open until the report is ready."
    var keepOpenHint: String? { isActive ? Self.keepOpenHint : nil }

    var steps: [ProgressStep] {
        let titles = ["Prepare video", "Upload", "Write up notes", "Locate parts", "Draw arrows"]
        let failedIndex = stage == .failed ? Self.stepIndex(failedStage: state?.failedStage) : nil
        let current = Self.stepIndex(completed: stage)
        return titles.enumerated().map { index, title in
            let status: ProgressStep.Status
            if let failedIndex {
                // While a retry runs, the step that failed is the one being redone.
                let atFailure: ProgressStep.Status = isRetrying ? .current : .failed
                status = index < failedIndex ? .done : (index == failedIndex ? atFailure : .pending)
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
        // The store is written before an update is published, so an update buffered while the stored
        // state was being read can be OLDER than what was read. Applying it would move the screen
        // back (and, if it was the last one, leave it there). Skip those; once an update is not
        // behind, the rest arrive in publish order and are all applied. A `.failed` update of the
        // current revision is never "behind": it is the run's last word, and a resumed run can fail at
        // an earlier stage than the one stored (the expired upload is redone and the network is down).
        isCatchingUp = true
        for await update in stream where update.id == runID {
            if isCatchingUp {
                if let state, update.isBehind(state), !update.isTerminalFailure(of: state) { continue }
                isCatchingUp = false
            }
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
        isCatchingUp = false  // a retry legitimately moves the run back from `.failed`
        updateIdleTimer()
        defer {
            isRetrying = false
            updateIdleTimer()
        }
        await pipeline.start(run: runID, config: configProvider.runConfig())
    }

    // MARK: Private

    private func loadStoredState() async {
        do {
            await apply(try await store.state(for: runID))
            loadError = nil
        } catch {
            loadError = "Couldn't open this inspection. Go back and try again."
        }
    }

    private func apply(_ newState: RunState) async {
        state = newState
        hasReport = newState.stage == .failed ? await store.hasCurrentReport(for: newState) : false
        updateIdleTimer()
    }

    /// A run that is neither done nor failed but has no task (the app was killed) would spin
    /// forever. `start` is ignored by the pipeline when the run already has a task.
    private func resumeIfNothingIsDriving() {
        guard isActive else { return }
        let pipeline = pipeline
        let store = store
        let runID = runID
        let revision = state?.revision ?? 0
        let liveConfig = configProvider.runConfig()
        // A run that was started with some settings resumes with those, not with whatever the
        // Playground holds now. The live config is the fallback (no revision yet, or no saved file).
        resumeTask = Task {
            let config = await Self.savedConfig(in: store, run: runID, revision: revision) ?? liveConfig
            await pipeline.start(run: runID, config: config)
        }
    }

    private static func savedConfig(in store: any InspectionStore, run: UUID, revision: Int) async -> GeminiRunConfig? {
        guard revision >= 1,
              let data = try? await store.read(.config(revision), run: run),
              let config = try? JSONDecoder().decode(GeminiRunConfig.self, from: data) else { return nil }
        return config
    }

    private func updateIdleTimer() {
        idleTimer.setDisabled(isScreenVisible && isActive)
    }
}

// MARK: - Ordering of states

extension RunState {
    /// Orders states of one run by how far it has got: revision first, then stage. A failed state
    /// sits just above the stage it failed on; one with no known stage counts as the newest.
    fileprivate var progressKey: (revision: Int, order: Int) {
        func rank(_ stage: RunStage) -> Int {
            switch stage {
            case .saved: 0
            case .compressed: 1
            case .uploading: 2
            case .uploaded: 3
            case .pass1Done: 4
            case .pass2Done: 5
            case .rendered: 6
            case .failed: Int.max / 4
            }
        }
        if stage == .failed {
            return (revision, failedStage.map { rank($0) * 2 + 1 } ?? Int.max)
        }
        return (revision, rank(stage) * 2)
    }

    /// `self` is a `.failed` update of the same revision as `other`: the end of that revision's work,
    /// whichever stage it failed at, so never stale relative to it.
    fileprivate func isTerminalFailure(of other: RunState) -> Bool {
        stage == .failed && revision == other.revision
    }

    /// `self` is strictly older than `other`.
    fileprivate func isBehind(_ other: RunState) -> Bool {
        let a = progressKey, b = other.progressKey
        return a.revision != b.revision ? a.revision < b.revision : a.order < b.order
    }
}

// MARK: - Report

struct ReportCard: Identifiable, Equatable {
    let id: String
    let severity: Severity
    let component: String
    /// `nil` when no measurement was spoken (the card then omits the line).
    let measuredValue: String?
    let customerSummary: String
    let transcript: String
    let hasArrow: Bool
    /// The annotated image, else the raw frame, else nothing (missing files are tolerated).
    var imageURL: URL?
    /// The two stored pictures, each `nil` when its file is missing. The photo viewer switches between them.
    var rawURL: URL? = nil
    var annotatedURL: URL? = nil
    /// Where the arrow points and which moment of the video the photo is, for the viewer's full-size re-read.
    var box: NormalizedBox? = nil
    var timestamp: Double? = nil
    /// The mechanic changed this finding.
    var isEdited = false
    /// The mechanic set the square, so redraws don't add room around it.
    var isExactBox = false
    /// Codes the mechanic said aloud.
    var troubleCodes: [String] = []

    /// Says why no arrow is drawn, but only when there is a frame the arrow would have been on.
    var showsNoArrowNote: Bool { !hasArrow && imageURL != nil }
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

    let emptyMessage = "No findings were recorded from this video. If you spoke findings, try a clearer recording."
    /// When the inspection was recorded (the run's creation), else when the report was made.
    private(set) var inspectionDate: Date?
    /// Pass 1 findings the app could not read (`dropped` in `pass1.json`). Zero when all were read.
    private(set) var droppedCount = 0

    /// A factual note for the report, or `nil` when every finding was read.
    var droppedNote: String? {
        switch droppedCount {
        case ..<1: nil
        case 1: "1 note from the video couldn't be included. Review the video to be sure nothing was missed."
        default: "\(droppedCount) notes from the video couldn't be included. Review the video to be sure nothing was missed."
        }
    }

    /// A loaded report with no findings. Never true while loading or after an error.
    var isEmpty: Bool { phase == .loaded && sections.isEmpty && removed.isEmpty }
    /// Findings the mechanic took off the report.
    private(set) var removed: [ReportCard] = []
    /// A change from the list (not the sheet) that could not be saved.
    var actionError: String?
    /// The revision on screen; edits belong to it.
    @ObservationIgnored private(set) var revision = 0
    @ObservationIgnored private var report: InspectionReport?
    @ObservationIgnored private var edits = ReportEdits(updatedAt: .distantPast)
    @ObservationIgnored private var reloadGeneration = 0
    @ObservationIgnored private var pendingChange: Task<Void, any Error>?

    @ObservationIgnored private let store: any InspectionStore
    @ObservationIgnored private let pipeline: any PipelineControlling
    @ObservationIgnored private let redactor: TextRedactor
    @ObservationIgnored private let annotator: any Annotating
    @ObservationIgnored private let frames: any FrameStripReading

    init(
        runID: UUID, store: any InspectionStore, pipeline: any PipelineControlling,
        redactor: TextRedactor = TextRedactor(), annotator: any Annotating = AnnotatedImageRenderer(), frames: any FrameStripReading = VideoFrameStrip()
    ) {
        self.frames = frames
        self.annotator = annotator
        self.runID = runID
        self.store = store
        self.pipeline = pipeline
        self.redactor = redactor
    }

    func load() async {
        phase = .loading
        await reload()
    }

    /// Reads the report and the edits again without going back to the spinner.
    func reload() async {
        reloadGeneration += 1
        let generation = reloadGeneration
        do {
            let report = try await pipeline.report(for: runID)
            // Both must succeed: without them edits could be skipped and the AI's text shown as final.
            let state = try await store.state(for: runID)
            let revision = await store.latestReportRevision(for: state) ?? state.revision
            let edits = revision >= 1 ? try await store.edits(revision: revision, run: runID) : nil
            guard generation == reloadGeneration else { return }
            self.report = report
            self.revision = revision
            self.edits = edits ?? ReportEdits(updatedAt: .distantPast)
            inspectionDate = state.createdAt
            await build(from: report, generation: generation)
            let dropped = await Self.droppedCount(in: store, run: runID, revision: revision)
            guard generation == reloadGeneration else { return }
            droppedCount = dropped
            phase = .loaded
        } catch {
            guard generation == reloadGeneration else { return }
            sections = []
            removed = []
            // The cause (a missing file, a decode error) is no use to a mechanic; the next step is.
            phase = .failed(redactor("Couldn't open this report. Go back and try again."))
        }
    }

    // MARK: Editing

    /// `nil` when the finding is not on screen.
    func makeEditor(for id: String) -> EditFindingViewModel? {
        guard let original = report?.findings.first(where: { $0.finding.id == id })?.finding,
              let card = (sections.flatMap(\.cards) + removed).first(where: { $0.id == id }) else { return nil }
        return EditFindingViewModel(report: self, original: original, card: card, saved: edits[findingID: id])
    }

    func makeAdjuster(
        for original: Finding, squareBox: [Int]?, pending: PickedFrame?, severity: Severity
    ) -> SquareAdjusterModel? {
        let id = original.id
        guard let entry = report?.findings.first(where: { $0.finding.id == id }) else { return nil }
        let savedTime = edits[findingID: id]?.frameTimestamp
        let source: RunFile = savedTime.map { .editedFrame(revision, id, Self.milliseconds($0)) } ?? .frame(revision, id)
        let baseTime = entry.usedTimestamp ?? original.timestampSeconds
        return SquareAdjusterModel(
            id: id, severity: severity, squareBox: squareBox, aiBox: entry.box2d, baseTime: baseTime,
            currentTime: pending?.timestamp ?? savedTime ?? baseTime, pendingFrame: pending?.jpeg,
            photoURL: store.url(for: source, run: runID), runID: runID, store: store, frames: frames)
    }

    /// The edit sheet's picture after an adjustment: the frame with the square exactly where it was put.
    func preview(_ photo: Data, box: [Int]?, severity: Severity) async -> Data {
        guard let box, let normalized = NormalizedBox(array: box),
              let drawn = try? await annotator.annotate(
                frameJPEG: photo, box: normalized, severity: severity, exact: true) else { return photo }
        return drawn
    }

    func restore(_ id: String) async {
        do {
            try await change(id) { $0.removed = nil }
        } catch {
            actionError = "Couldn't restore that finding. Try again."
        }
    }

    func markRemoved(_ id: String) async throws {
        try await change(id) { $0.removed = true }
    }

    /// Keeps the removed flag as it is: saving the text of a finding doesn't bring it back.
    func saveFields(_ fields: FindingOverride, frameJPEG: Data? = nil) async throws {
        try await change(fields.findingID, newFrame: frameJPEG) { current in
            let removed = current.removed
            current = fields
            current.removed = removed
        }
    }

    func clearEdits(_ id: String) async throws {
        try await change(id) { $0 = FindingOverride(findingID: id) }
    }

    /// Changes run one after another: two at once would each read the same file, and one would be lost.
    private func change(
        _ id: String, newFrame: Data? = nil, _ edit: @escaping @MainActor (inout FindingOverride) -> Void
    ) async throws {
        let previous = pendingChange
        let next = Task {
            _ = await previous?.result
            try await self.apply(id, newFrame: newFrame, edit)
        }
        pendingChange = next
        try await next.value
    }

    /// Pictures first, `edits.json` last, so a failure part way changes nothing on the report.
    private func apply(
        _ id: String, newFrame: Data?, _ edit: @MainActor (inout FindingOverride) -> Void
    ) async throws {
        guard let report, revision >= 1 else { throw ReportPipelineError.reportNotFound(runID) }
        var updated = try await store.edits(revision: revision, run: runID) ?? ReportEdits(updatedAt: .now)
        var override = updated[findingID: id] ?? FindingOverride(findingID: id)
        edit(&override)
        updated.set(override)
        updated.updatedAt = .now
        if let newFrame, let time = override.frameTimestamp {
            try await store.write(newFrame, .editedFrame(revision, id, Self.milliseconds(time)), run: runID)
        }
        let preview = ReportEdits.merge(report, with: updated)
        if let item = (preview.findings + preview.removed).first(where: { $0.entry.finding.id == id }),
           override.severity != nil || override.squareBox != nil || override.frameTimestamp != nil {
            try await redraw(item, saved: override)
        }
        try await store.saveEdits(updated, revision: revision, run: runID)
        let merged = ReportEdits.merge(report, with: updated)
        let revision = self.revision
        // The Home list's numbers. Only for the current revision; a failure here loses no edit.
        _ = try? await store.update(runID) { state in
            guard state.revision == revision else { return }
            state.findingCount = merged.count
            state.worstSeverity = merged.worstSeverity
        }
        await reload()
    }

    private static func milliseconds(_ seconds: Double) -> Int { Int((seconds * 1000).rounded()) }

    /// The finding's picture with its square and colour as edited. `nil` when there is nothing to draw on.
    @discardableResult
    private func redraw(_ item: MergedFinding, saved: FindingOverride) async throws -> URL? {
        let id = item.entry.finding.id
        let severity = item.entry.finding.severity
        let time = saved.frameTimestamp.map(Self.milliseconds)
        let source: RunFile = time.map { .editedFrame(revision, id, $0) } ?? .frame(revision, id)
        guard let box = item.entry.box2d, let normalized = NormalizedBox(array: box),
              let frame = try await store.read(source, run: runID) else { return nil }
        let file = RunFile.editedAnnotated(revision, id, severity, box, time, item.isExactBox)
        let url = store.url(for: file, run: runID)
        if !FileManager.default.fileExists(atPath: url.path) {
            let image = try await annotator.annotate(
                frameJPEG: frame, box: normalized, severity: severity, exact: item.isExactBox)
            try await store.write(image, file, run: runID)
        }
        return url
    }

    /// The `dropped` entries of this revision's `pass1.json`, counted without re-decoding the
    /// model's raw reply (only the `dropped` key is read). Any problem counts as none.
    private static func droppedCount(in store: any InspectionStore, run: UUID, revision: Int) async -> Int {
        struct Dropped: Decodable { var dropped: [DroppedFinding]? }
        guard revision >= 1,
              let data = try? await store.read(.pass1(revision), run: run),
              let file = try? JSONDecoder().decode(Dropped.self, from: data) else { return 0 }
        return file.dropped?.count ?? 0
    }

    private func build(from report: InspectionReport, generation: Int) async {
        let merged = ReportEdits.merge(report, with: edits)
        let originals = Dictionary(report.findings.map { ($0.finding.id, $0.finding.severity) }, uniquingKeysWith: { a, _ in a })
        var cards: [ReportCard] = []
        for item in merged.findings {
            var card = card(for: item.entry, revision: revision)
            card.isEdited = item.isEdited
            card.isExactBox = item.isExactBox
            let saved = edits[findingID: card.id]
            if let time = saved?.frameTimestamp {
                let url = store.url(for: .editedFrame(revision, card.id, Self.milliseconds(time)), run: runID)
                card.rawURL = FileManager.default.fileExists(atPath: url.path) ? url : nil
            }
            if let saved, originals[card.id] != card.severity || saved.squareBox != nil || saved.frameTimestamp != nil {
                // Never the old picture: the redrawn one, or failing that the plain frame.
                let redrawn = card.rawURL == nil ? nil : try? await redraw(item, saved: saved)
                card.annotatedURL = redrawn ?? nil
                card.imageURL = card.annotatedURL ?? card.rawURL
            }
            cards.append(card)
        }
        // A newer reload started while pictures were being drawn: its content wins.
        guard generation == reloadGeneration else { return }
        removed = merged.removed.map { card(for: $0.entry, revision: revision) }
        // Fixed Red, Yellow, Green order; cards keep the merged order inside each section.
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
            measuredValue: measured.isEmpty ? nil : measured,
            customerSummary: finding.customerSummary,
            transcript: finding.techTranscript,
            hasArrow: entry.hasArrow,
            imageURL: existing(.annotated(revision, finding.id), revision: revision)
                ?? existing(.frame(revision, finding.id), revision: revision),
            rawURL: existing(.frame(revision, finding.id), revision: revision),
            annotatedURL: existing(.annotated(revision, finding.id), revision: revision),
            box: entry.box2d.flatMap(NormalizedBox.init(array:)),
            timestamp: entry.usedTimestamp,
            troubleCodes: finding.dtcCodes)
    }

    private func existing(_ file: RunFile, revision: Int) -> URL? {
        guard revision >= 1 else { return nil }
        let url = store.url(for: file, run: runID)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
