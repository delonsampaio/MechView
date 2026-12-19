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

extension GeminiVideoService {
    static let uploadMimeType = "video/mp4"

    /// Makes sure the run's compressed video sits in the Files API and is `ACTIVE`.
    ///
    /// - A fresh, active record is returned as is (no network call).
    /// - A fresh record that is not yet active (a crash while polling) only resumes polling.
    /// - A stale or missing record uploads again. The record is saved with stage `.uploading`
    ///   straight after the upload finalizes, before any polling.
    ///
    /// A file the API reports as failed marks the run `.failed` at `.uploading` and rethrows.
    /// Other errors (network, timeout) leave the run at `.uploading` so a retry resumes.
    public func ensureUpload(run: UUID, compressedURL: URL) async throws -> UploadRecord {
        var state = try await store.state(for: run)

        if let existing = state.upload, UploadPolicy.isFresh(existing, now: now()) {
            if existing.isActive { return existing }
            return try await finishUpload(of: existing, state: state)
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
        state.upload = record
        state.stage = .uploading
        state.failedStage = nil
        state.failureMessage = nil
        try await store.save(state)

        return try await finishUpload(of: record, state: state, justUploaded: file)
    }

    /// Polls until the file is active, then saves the record active and the stage `.uploaded`.
    private func finishUpload(
        of record: UploadRecord,
        state: RunState,
        justUploaded: GeminiFile? = nil
    ) async throws -> UploadRecord {
        var state = state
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
            var done = record
            done.uri = active.uri.isEmpty ? record.uri : active.uri
            done.isActive = true
            state.upload = done
            state.stage = .uploaded
            state.failedStage = nil
            state.failureMessage = nil
            try await store.save(state)
            return done
        } catch let error as GeminiError {
            if case .fileFailed = error {
                // A failed Files API file never recovers, so drop the record: a retry uploads afresh.
                state.upload = nil
                state.stage = .failed
                state.failedStage = .uploading
                state.failureMessage = error.errorDescription ?? "The video upload failed."
                try await store.save(state)
            }
            throw error
        }
    }
}
