import Foundation

public enum ReportPipelineError: Error, Equatable, LocalizedError {
    case reportNotFound(UUID)
    case compressionProducedNoFile

    public var errorDescription: String? {
        switch self {
        case .reportNotFound: "This inspection has no report yet."
        case .compressionProducedNoFile: "The video could not be prepared for upload."
        }
    }
}

/// Drives a run through `saved → compressed → uploading → uploaded → pass1Done → pass2Done →
/// rendered` (SPEC section 5.2). Each stage is skipped when its output exists and validates, so
/// a failed or cancelled run continues where it stopped. At most one task runs per run id.
public actor ReportPipeline {
    private let store: InspectionStore
    private let service: GeminiVideoService
    private let compressor: VideoCompressing
    private let frameFactory: FrameSourceFactory
    private let annotator: Annotating
    private let now: @Sendable () -> Date

    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var continuations: [UUID: AsyncStream<RunState>.Continuation] = [:]

    public init(
        store: InspectionStore,
        service: GeminiVideoService,
        compressor: VideoCompressing,
        frameFactory: FrameSourceFactory,
        annotator: Annotating,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.service = service
        self.compressor = compressor
        self.frameFactory = frameFactory
        self.annotator = annotator
        self.now = now
    }

    // MARK: Public API

    /// Runs (or resumes) the run to `.rendered`. Never throws: a failure is recorded in the run's
    /// state (`stage == .failed`, `failedStage`, `failureMessage`). A call while this run already
    /// has a task is ignored. Cancelling the caller cancels the work and leaves the run resumable.
    public func start(run: UUID, config: GeminiRunConfig) async {
        // The task is registered before the first `await`: the actor can be re-entered at any
        // suspension point, and a second call must already see it.
        guard tasks[run] == nil else { return }
        let task = Task { await self.drive(run: run, config: config, newRevision: false) }
        tasks[run] = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Starts a new revision (`r<N+1>/`), reusing the upload: Pass 1, Pass 2, annotate, render.
    /// Same registration, failure and cancellation rules as `start`.
    public func rerunPass1(run: UUID, config: GeminiRunConfig) async {
        guard tasks[run] == nil else { return }
        let task = Task { await self.drive(run: run, config: config, newRevision: true) }
        tasks[run] = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// A new stream for every call. Every state change of every run is yielded to all live streams.
    public func updates() -> AsyncStream<RunState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: RunState.self, bufferingPolicy: .unbounded)
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    /// The newest report written for the run (the current revision's, or an older one if the
    /// current revision has not rendered yet).
    public func report(for run: UUID) async throws -> InspectionReport {
        let state = try await store.state(for: run)
        var revision = state.revision
        while revision >= 1 {
            if let report = await loadReport(run: run, revision: revision) { return report }
            revision -= 1
        }
        throw ReportPipelineError.reportNotFound(run)
    }

    // MARK: Driving a run

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    private func drive(run: UUID, config: GeminiRunConfig, newRevision: Bool) async {
        defer { tasks[run] = nil }
        var working = RunStage.compressed
        do {
            try await execute(run: run, config: config, newRevision: newRevision, working: &working)
        } catch {
            await recordFailure(error, run: run, stage: working)
        }
    }

    /// `working` names the stage in progress so a failure can be attributed to it.
    private func execute(
        run: UUID, config: GeminiRunConfig, newRevision: Bool, working: inout RunStage
    ) async throws {
        let state = try await store.state(for: run)
        var completed = Self.completedRank(of: state)

        let revision: Int
        if newRevision {
            revision = try await store.beginRevision(for: run, config: config)
            completed = min(completed, Rank.uploaded)
        } else if state.revision >= 1 {
            revision = state.revision
            if completed >= Rank.rendered, await loadReport(run: run, revision: revision) != nil { return }
        } else {
            revision = try await store.beginRevision(for: run, config: config)
        }

        if state.stage == .failed || newRevision {
            let resumeStage = Self.stage(forRank: completed)
            try await mutate(run) {
                $0.stage = resumeStage
                $0.failedStage = nil
                $0.failureMessage = nil
            }
        }

        let findings: [Finding]
        if completed >= Rank.pass1Done, let saved = await loadPass1(run: run, revision: revision) {
            findings = saved.findings
        } else {
            try Task.checkCancellation()
            try await prepareUpload(run: run, state: state, completed: &completed, working: &working)

            try Task.checkCancellation()
            working = .pass1Done
            findings = try await service.runPass1(run: run, revision: revision, config: config)
            await publishCurrent(run)
        }

        try Task.checkCancellation()
        working = .pass2Done
        let original = store.url(for: .original(state.originalFileName), run: run)
        let frames = try await frameFactory.frames(for: original)
        // Findings whose `pass2/<id>.json` is clean come back without a network call.
        let outcomes = try await service.runPass2(
            run: run, revision: revision, findings: findings, config: config, frames: frames)
        await publishCurrent(run)

        try Task.checkCancellation()
        working = .rendered
        try await render(run: run, revision: revision, config: config, findings: findings, outcomes: outcomes)
    }

    /// Compress (if needed) and upload (if needed). Leaves the run at `.uploaded`.
    private func prepareUpload(
        run: UUID, state: RunState, completed: inout Int, working: inout RunStage
    ) async throws {
        let compressedURL = store.url(for: .compressed, run: run)
        if completed < Rank.compressed || !Self.hasContent(compressedURL) {
            working = .compressed
            // A compressed file from a run that never reached `.compressed` may be partial.
            try? FileManager.default.removeItem(at: compressedURL)
            do {
                try await compressor.compress(
                    original: store.url(for: .original(state.originalFileName), run: run), to: compressedURL)
                guard Self.hasContent(compressedURL) else { throw ReportPipelineError.compressionProducedNoFile }
            } catch {
                try? FileManager.default.removeItem(at: compressedURL)
                throw error
            }
            if completed < Rank.compressed {
                completed = Rank.compressed
                try await mutate(run) { $0.stage = .compressed }
            }
        }

        try Task.checkCancellation()
        working = .uploading
        if completed < Rank.uploaded {
            try await mutate(run) { $0.stage = .uploading }
        }
        _ = try await service.ensureUpload(run: run, compressedURL: compressedURL)
        try await mutate(run) {
            if Self.rank(of: $0.stage) < Rank.uploaded { $0.stage = .uploaded }
        }
        completed = max(completed, Rank.uploaded)
    }

    /// Annotates each finding's stored frame, writes `r<N>/report.json` and the run's summary.
    private func render(
        run: UUID, revision: Int, config: GeminiRunConfig, findings: [Finding], outcomes: [Pass2Outcome]
    ) async throws {
        let boxes = Dictionary(outcomes.map { ($0.findingID, $0.box) }, uniquingKeysWith: { first, _ in first })
        for finding in findings {
            try Task.checkCancellation()
            guard let frame = try await store.read(.frame(revision, finding.id), run: run) else { continue }
            let box = boxes[finding.id] ?? nil
            let image = try await annotator.annotate(frameJPEG: frame, box: box, severity: finding.severity)
            try await store.write(image, .annotated(revision, finding.id), run: run)
        }

        let report = InspectionReport.make(
            runID: run, createdAt: now(), modelID: config.modelID, findings: findings, outcomes: outcomes)
        try await store.write(try GeminiVideoService.fileEncoder.encode(report), .report(revision), run: run)

        let failures = outcomes.filter { $0.errorMessage != nil }
        // A retry must not put the AI's numbers back over the mechanic's. Unreadable edits: leave them.
        let summary: (count: Int, worst: Severity?)?
        do {
            let edits = try await store.edits(revision: revision, run: run) ?? ReportEdits(updatedAt: now())
            let merged = ReportEdits.merge(report, with: edits)
            summary = (merged.count, merged.worstSeverity)
        } catch {
            summary = nil
        }
        // Findings whose Pass 2 failed are in the report without an arrow. The run stays
        // retryable at Pass 2 (which only repeats those findings) instead of claiming success.
        let message = failures.first.map { first in
            "\(failures.count) of \(outcomes.count) findings could not be located in their frames "
                + "(\(first.errorMessage ?? "unknown error")). The report is ready without those arrows; retry to try again."
        }
        try await mutate(run) {
            if let summary {
                $0.findingCount = summary.count
                $0.worstSeverity = summary.worst
            }
            if let message {
                $0.stage = .failed
                $0.failedStage = .pass2Done
                $0.failureMessage = message
            } else {
                $0.stage = .rendered
                $0.failedStage = nil
                $0.failureMessage = nil
            }
        }
    }

    // MARK: State

    /// Changes only what `change` touches in one atomic store update, then tells every
    /// subscriber. Never saves a copy read before a long call.
    @discardableResult
    private func mutate(_ run: UUID, _ change: @Sendable (inout RunState) -> Void) async throws -> RunState {
        let state = try await store.update(run, change)
        publish(state)
        return state
    }

    private func publish(_ state: RunState) {
        for continuation in continuations.values { continuation.yield(state) }
    }

    /// For changes the service saved itself.
    private func publishCurrent(_ run: UUID) async {
        if let state = try? await store.state(for: run) { publish(state) }
    }

    private func recordFailure(_ error: Error, run: UUID, stage: RunStage) async {
        // Cancellation is not a failure: the run stays at its last finished stage and resumes later.
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        let message = Self.message(for: error, stage: stage)
        _ = try? await mutate(run) {
            $0.stage = .failed
            $0.failedStage = stage
            $0.failureMessage = message
        }
    }

    // MARK: Files

    private func loadPass1(run: UUID, revision: Int) async -> Pass1File? {
        guard let data = try? await store.read(.pass1(revision), run: run) else { return nil }
        return try? JSONDecoder().decode(Pass1File.self, from: data)
    }

    private func loadReport(run: UUID, revision: Int) async -> InspectionReport? {
        guard let data = try? await store.read(.report(revision), run: run) else { return nil }
        return try? JSONDecoder().decode(InspectionReport.self, from: data)
    }

    private static func hasContent(_ url: URL) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        return size > 0
    }

    // MARK: Stage order

    private enum Rank {
        static let saved = 0, compressed = 1, uploading = 2, uploaded = 3, pass1Done = 4, pass2Done = 5, rendered = 6
    }

    private static func rank(of stage: RunStage) -> Int {
        switch stage {
        case .saved: Rank.saved
        case .compressed: Rank.compressed
        case .uploading: Rank.uploading
        case .uploaded: Rank.uploaded
        case .pass1Done: Rank.pass1Done
        case .pass2Done: Rank.pass2Done
        case .rendered: Rank.rendered
        case .failed: -1
        }
    }

    private static func stage(forRank rank: Int) -> RunStage {
        switch rank {
        case Rank.compressed: .compressed
        case Rank.uploading: .uploading
        case Rank.uploaded: .uploaded
        case Rank.pass1Done: .pass1Done
        case Rank.pass2Done: .pass2Done
        case Rank.rendered: .rendered
        default: .saved
        }
    }

    /// The last stage whose output exists. A failed run resumes at the stage it failed on.
    private static func completedRank(of state: RunState) -> Int {
        guard state.stage == .failed else { return rank(of: state.stage) }
        return max(0, rank(of: state.failedStage ?? .saved) - 1)
    }

    // MARK: Messages

    static func message(for error: Error, stage: RunStage) -> String {
        if let error = error as? GeminiError, let text = error.errorDescription { return text }
        if let error = error as? GeminiVideoServiceError, let text = error.errorDescription { return text }
        if let error = error as? ReportPipelineError, let text = error.errorDescription { return text }
        if error is URLError {
            return "Couldn't reach the report service. Check your internet connection and try again."
        }
        let step: String
        switch stage {
        case .compressed: step = "Preparing the video"
        case .uploading: step = "Uploading the video"
        case .pass1Done: step = "Reading the findings"
        case .pass2Done: step = "Locating parts"
        default: step = "Building the report"
        }
        return "\(step) failed. Try again."
    }
}
