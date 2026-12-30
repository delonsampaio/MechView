import Foundation

/// The network stages of a run: upload (this file, part 1), then Pass 1 and Pass 2.
/// Stateless: every durable fact goes through the `InspectionStore` (SPEC section 5.2).
public struct GeminiVideoService: Sendable {
    let client: GeminiClient
    let store: InspectionStore
    let now: @Sendable () -> Date
    let pollEvery: Duration
    let pollTimeout: Duration
    let sleep: @Sendable (Duration) async throws -> Void

    /// `pollEvery`, `pollTimeout` and `sleep` only exist so tests can poll without waiting.
    public init(
        client: GeminiClient,
        store: InspectionStore,
        now: @escaping @Sendable () -> Date,
        pollEvery: Duration = .seconds(5),
        pollTimeout: Duration = .seconds(600),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.client = client
        self.store = store
        self.now = now
        self.pollEvery = pollEvery
        self.pollTimeout = pollTimeout
        self.sleep = sleep
    }
}

// MARK: - Upload

/// Why a stage could not start.
public enum GeminiVideoServiceError: Error, Equatable, LocalizedError {
    /// Pass 1 needs an active, fresh upload record; run `ensureUpload` first.
    case uploadNotReady

    public var errorDescription: String? {
        switch self {
        case .uploadNotReady: "The video is not uploaded yet, or the upload has expired."
        }
    }
}

// MARK: - State

extension GeminiVideoService {
    /// Every save in this service goes through the store's atomic `update`: a long network call
    /// can finish after another writer (a revision bump, the Home summary) changed the state, and
    /// a copy read before the call, or a read and a save with a suspension between them, would
    /// write those fields back stale.
    @discardableResult
    func mutateState(run: UUID, _ change: @Sendable (inout RunState) -> Void) async throws -> RunState {
        try await store.update(run, change)
    }
}

extension GeminiVideoService {
    static let uploadMimeType = "video/mp4"

    /// Makes sure the run's compressed video sits in the Files API and is `ACTIVE`.
    ///
    /// - A fresh, active record is returned as is (no network call).
    /// - A fresh record that is not yet active (a crash while polling) only resumes polling.
    /// - A fresh record the server answers 403 or 404 for is dropped and uploaded again, once.
    /// - A stale or missing record uploads again. The record is saved with stage `.uploading`
    ///   straight after the upload finalizes, before any polling.
    ///
    /// A file the API reports as failed marks the run `.failed` at `.uploading` and rethrows.
    /// Other errors (network, timeout) leave the run at `.uploading` so a retry resumes.
    public func ensureUpload(run: UUID, compressedURL: URL) async throws -> UploadRecord {
        let state = try await store.state(for: run)

        if let existing = state.upload, UploadPolicy.isFresh(existing, now: now()) {
            if existing.isActive { return existing }
            do {
                return try await finishUpload(of: existing, run: run)
            } catch let error as GeminiError where Self.isFileGone(error) {
                // The server no longer has (or no longer lets this key see) the file: forget the
                // record and upload once more in this call.
                try await mutateState(run: run) { $0.upload = nil }
            }
        }

        let file = try await client.uploadFile(
            at: compressedURL,
            mimeType: Self.uploadMimeType,
            displayName: "mechview-\(run.uuidString)"
        )
        let record = UploadRecord(
            name: file.name,
            uri: file.uri,
            mimeType: file.mimeType ?? Self.uploadMimeType,
            uploadedAt: now(),
            isActive: false
        )
        try await mutateState(run: run) { state in
            state.upload = record
            state.stage = .uploading
            state.failedStage = nil
            state.failureMessage = nil
        }

        return try await finishUpload(of: record, run: run, justUploaded: file)
    }

    /// The file is gone or not visible to this key. Polling `files/<name>` makes any 403 or 404
    /// about that file; elsewhere the client's own `.fileUnavailable` says so.
    private static func isFileGone(_ error: GeminiError) -> Bool {
        switch error {
        case .fileUnavailable: true
        case .http(let status, _): status == 403 || status == 404
        default: false
        }
    }

    /// Polls until the file is active, then saves the record active and the stage `.uploaded`.
    private func finishUpload(
        of record: UploadRecord,
        run: UUID,
        justUploaded: GeminiFile? = nil
    ) async throws -> UploadRecord {
        do {
            let current: GeminiFile
            if let justUploaded {
                current = justUploaded
            } else {
                current = try await client.file(named: record.name)
            }
            let active = try await client.waitUntilActive(
                current,
                pollEvery: pollEvery,
                timeout: pollTimeout,
                sleep: sleep
            )
            let done = {
                var done = record
                done.uri = active.uri.isEmpty ? record.uri : active.uri
                done.isActive = true
                return done
            }()
            try await mutateState(run: run) { state in
                state.upload = done
                state.stage = .uploaded
                state.failedStage = nil
                state.failureMessage = nil
            }
            return done
        } catch let error as GeminiError {
            if case .fileFailed = error {
                // A failed Files API file never recovers, so drop the record: a retry uploads afresh.
                let message = error.errorDescription ?? "The video upload failed."
                try await mutateState(run: run) { state in
                    state.upload = nil
                    state.stage = .failed
                    state.failedStage = .uploading
                    state.failureMessage = message
                }
            }
            throw error
        }
    }
}

// MARK: - Pass 1

/// What `r<N>/pass1.json` holds (SPEC section 5.2).
struct Pass1File: Codable, Sendable {
    var rawResponse: String
    var findings: [Finding]
    var dropped: [DroppedFinding]
}

extension GeminiVideoService {
    static var fileEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func redacted(_ log: CallLog) -> CallLog {
        var log = log
        log.redactedHeaders = Redactor.redact(headers: log.redactedHeaders)
        if let text = String(data: log.requestBody, encoding: .utf8) {
            log.requestBody = Data(Redactor.redact(text: text).utf8)
        }
        return log
    }

    private static func seconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = ContinuousClock.now - start
        return max(0, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
    }

    /// Keeps the Playground able to show the request of a failed Pass 1 (`pass1.call.json`). Best
    /// effort: a storage problem here must not hide the real error, so it is ignored.
    private func persistFailedPass1Call(run: UUID, revision: Int, log: CallLog) async {
        var log = log
        if let message = log.errorMessage { log.errorMessage = String(Redactor.redact(text: message).prefix(300)) }
        guard let data = try? Self.fileEncoder.encode(Self.redacted(log)) else { return }
        try? await store.write(data, .pass1Call(revision), run: run)
    }

    /// The same for a call that threw: the request is known, the response only as far as the error says.
    private func persistFailedPass1Call(
        run: UUID, revision: Int, model: String, body: Data, error: GeminiError, seconds: Double
    ) async {
        let status: Int
        switch error {
        case .http(let code, _), .fileUnavailable(let code, _): status = code
        case .quotaExhausted: status = 429
        default: status = 0
        }
        let log = CallLog(
            method: "POST", path: "/v1beta/models/\(model):generateContent",
            redactedHeaders: ["content-type": "application/json"],
            requestBody: body, statusCode: status, durationSeconds: seconds,
            errorMessage: error.technicalDescription)
        await persistFailedPass1Call(run: run, revision: revision, log: log)
    }

    /// Video in, findings out (SPEC section 6.2).
    ///
    /// The model's ids and order are ignored: timestamps are clamped to the run's duration,
    /// ids `f1, f2, ...` follow timestamp order, and the result is ordered Red, Yellow, Green
    /// then Safety, Reliability, Maintenance. Writes `r<revision>/pass1.json`, then moves the
    /// run to `.pass1Done`. An empty result is valid.
    public func runPass1(run: UUID, revision: Int, config: GeminiRunConfig) async throws -> [Finding] {
        let state = try await store.state(for: run)
        guard let upload = state.upload, upload.isActive, UploadPolicy.isFresh(upload, now: now()) else {
            throw GeminiVideoServiceError.uploadNotReady
        }

        let body = try PromptBuilder.pass1Body(config: config, fileURI: upload.uri, mimeType: upload.mimeType)
        let response: GeminiResponse
        let started = ContinuousClock.now
        do {
            response = try await client.generate(model: config.modelID, body: body)
        } catch let error as GeminiError {
            // Log the failed request first: nothing after this may skip it or replace `error`.
            await persistFailedPass1Call(
                run: run, revision: revision, model: config.modelID, body: body, error: error,
                seconds: Self.seconds(since: started))
            if case .fileUnavailable = error {
                // The client found the uploaded file gone or not visible to this key: a retry must
                // upload again instead of failing until the record expires. Best effort, so a
                // storage problem cannot replace the real error.
                _ = try? await mutateState(run: run) { $0.upload = nil }
            }
            throw error
        }
        let decoded: Pass1Decoding
        do {
            decoded = try Pass1Decoder.decode(Data(response.text.utf8))
        } catch {
            // The call itself worked, so its own log is kept; the reply just was not usable.
            var log = response.log
            log.errorMessage = "The reply was not the expected JSON."
            await persistFailedPass1Call(run: run, revision: revision, log: log)
            throw error
        }

        let findings = FindingSorter.sorted(
            FindingSorter.assigningIDs(decoded.findings, videoDuration: state.durationSeconds))

        // Pass 2 results, frames, annotated images and the report of this revision belong to its
        // previous Pass 1 (a resume after a lost `pass1.json`): drop them so they cannot attach to
        // the new findings, and record the config this Pass 1 actually used.
        try await store.removeDerivedFiles(revision: revision, run: run)
        try await store.write(try Self.fileEncoder.encode(config), .config(revision), run: run)
        // The Playground shows this call. The client already masks the key; mask again so the file
        // is key-free whatever client produced the log.
        try await store.write(try Self.fileEncoder.encode(Self.redacted(response.log)), .pass1Call(revision), run: run)
        let file = Pass1File(rawResponse: response.text, findings: findings, dropped: decoded.dropped)
        try await store.write(try Self.fileEncoder.encode(file), .pass1(revision), run: run)

        try await mutateState(run: run) { state in
            state.stage = .pass1Done
            state.failedStage = nil
            state.failureMessage = nil
            state.findingCount = findings.count
            state.worstSeverity = findings.first?.severity
            state.spokenOdometer = decoded.odometer
            state.shownOdometer = decoded.shownOdometer
            state.odometerSeconds = decoded.odometerSeconds
        }
        return findings
    }
}

// MARK: - Pass 2

/// The result of locating one finding's defect in its frame.
public struct Pass2Outcome: Sendable, Equatable {
    public var findingID: String
    /// `nil` when the part was not located or the call failed.
    public var box: NormalizedBox?
    /// The timestamp of the frame the box belongs to (`frames/<id>.jpg`).
    public var usedTimestamp: Double
    /// Set when the call or its reply failed; such findings are retried on resume.
    public var errorMessage: String?

    public init(findingID: String, box: NormalizedBox?, usedTimestamp: Double, errorMessage: String? = nil) {
        self.findingID = findingID
        self.box = box
        self.usedTimestamp = usedTimestamp
        self.errorMessage = errorMessage
    }
}

/// What `r<N>/pass2/<id>.json` holds.
struct Pass2File: Codable, Sendable {
    var usedTimestamp: Double
    var box2d: [Int]?
    var found: Bool
    var error: String?

    private enum CodingKeys: String, CodingKey {
        case usedTimestamp, found, error
        case box2d = "box_2d"
    }

    init(outcome: Pass2Outcome) {
        usedTimestamp = outcome.usedTimestamp
        box2d = outcome.box.map { [$0.ymin, $0.xmin, $0.ymax, $0.xmax] }
        found = outcome.box != nil
        error = outcome.errorMessage
    }

    func outcome(findingID: String) -> Pass2Outcome {
        Pass2Outcome(
            findingID: findingID,
            box: found ? box2d.flatMap(NormalizedBox.init(array:)) : nil,
            usedTimestamp: usedTimestamp,
            errorMessage: error)
    }
}

extension GeminiVideoService {
    /// Locates each finding's part in a still frame (SPEC section 6.4). Outcomes come back in
    /// finding order. A finding whose call fails or whose reply cannot be read gets an outcome
    /// with `errorMessage` set and no box; it never fails the others. Only cancellation and
    /// storage failures throw.
    ///
    /// At most `config.pass2Concurrency` findings run at once (a sliding window: the next one
    /// starts when one finishes). Findings with a clean `pass2/<id>.json` (no `error`) and a stored
    /// `frames/<id>.jpg` are not called again. The run moves to `.pass2Done` only when no outcome has an error.
    public func runPass2(
        run: UUID,
        revision: Int,
        findings: [Finding],
        config: GeminiRunConfig,
        frames: FrameProviding
    ) async throws -> [Pass2Outcome] {
        // An empty list would otherwise skip every cancellation check below.
        try Task.checkCancellation()
        let cache = FrameCache(frames: frames)
        let cap = max(1, config.pass2Concurrency)
        var outcomes = [Pass2Outcome?](repeating: nil, count: findings.count)

        try await withThrowingTaskGroup(of: (Int, Pass2Outcome).self) { group in
            var next = 0
            func start() {
                let index = next
                next += 1
                group.addTask {
                    (index, try await self.pass2Outcome(
                        for: findings[index], run: run, revision: revision,
                        config: config, frames: frames, cache: cache))
                }
            }
            while next < min(cap, findings.count) { start() }
            while let (index, outcome) = try await group.next() {
                outcomes[index] = outcome
                try Task.checkCancellation()
                if next < findings.count { start() }
            }
        }

        let result = outcomes.compactMap { $0 }
        if result.allSatisfy({ $0.errorMessage == nil }) {
            try await mutateState(run: run) { state in
                state.stage = .pass2Done
                state.failedStage = nil
                state.failureMessage = nil
            }
        }
        return result
    }

    /// `t`, then `t + 1`, then `t - 1`, each clamped to `[0, duration]`; a timestamp that
    /// lands in a 0.1 s bucket already in the list is dropped.
    static func candidateTimestamps(for t: Double, duration: Double) -> [Double] {
        let upper = duration.isNaN ? 0 : max(duration, 0)
        var seen = Set<Int>()
        var result: [Double] = []
        for raw in [t, t + 1, t - 1] {
            let clamped = raw.isNaN ? 0 : min(max(raw, 0), upper)
            if seen.insert(FrameCache.bucket(clamped)).inserted { result.append(clamped) }
        }
        return result
    }

    private func pass2Outcome(
        for finding: Finding,
        run: UUID,
        revision: Int,
        config: GeminiRunConfig,
        frames: FrameProviding,
        cache: FrameCache
    ) async throws -> Pass2Outcome {
        try Task.checkCancellation()

        if let data = try await store.read(.pass2(revision, finding.id), run: run),
           let saved = try? JSONDecoder().decode(Pass2File.self, from: data),
           saved.error == nil,
           // The report needs the frame the box belongs to: without it the finding is redone.
           try await store.read(.frame(revision, finding.id), run: run) != nil {
            return saved.outcome(findingID: finding.id)
        }

        let candidates = Self.candidateTimestamps(for: finding.timestampSeconds, duration: frames.durationSeconds)
        var outcome = Pass2Outcome(findingID: finding.id, box: nil, usedTimestamp: candidates[0])
        // The frame the outcome belongs to. Until something is located (or a reply fails) that is
        // the frame at `t`, which is shown without an arrow.
        var used: Data?

        for (position, timestamp) in candidates.enumerated() {
            let jpeg: Data
            do {
                jpeg = try await cache.jpeg(at: timestamp)
            } catch {
                // A fallback frame that cannot be extracted (zero tolerance often fails at exactly
                // the video's end) is skipped: the finding then still renders without an arrow.
                // Only a failure at `t` itself is an error.
                let message = try describe(error)
                if position > 0 { continue }
                outcome.errorMessage = message
                break
            }
            if position == 0 { used = jpeg }

            do {
                let body = try PromptBuilder.pass2Body(
                    config: config, component: finding.component,
                    visualTargetHint: finding.visualTargetHint, jpeg: jpeg)
                let response = try await client.generate(model: config.modelID, body: body)
                guard let result = try? JSONDecoder().decode(Pass2Result.self, from: Data(response.text.utf8)) else {
                    throw Pass2ReplyError.unreadable
                }
                if result.found, let box = result.validBox {
                    outcome.box = box
                    outcome.usedTimestamp = timestamp
                    used = jpeg
                    break
                }
            } catch {
                outcome.errorMessage = try describe(error)
                outcome.usedTimestamp = timestamp
                used = jpeg
                break
            }
        }

        if let used {
            try await store.write(used, .frame(revision, finding.id), run: run)
        }
        try await store.write(try Self.fileEncoder.encode(Pass2File(outcome: outcome)), .pass2(revision, finding.id), run: run)
        return outcome
    }

    private enum Pass2ReplyError: Error, LocalizedError {
        case unreadable
        var errorDescription: String? { "Gemini's reply could not be read (missing or invalid \"found\")." }
    }

    /// Turns a per-finding failure into text. Cancellation is not a failure: it propagates.
    private func describe(_ error: Error) throws -> String {
        if error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled {
            throw CancellationError()
        }
        // A `GeminiError` is key-free by construction. Any other error (a URL error carrying a request
        // URL, say) is redacted before it is written to `pass2/<id>.json` or shown.
        if let known = error as? GeminiError { return known.technicalDescription }
        return Redactor.redact(text: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }
}
