import Foundation

public enum InspectionStoreError: Error, Equatable {
    case runNotFound(UUID)
}

/// Owns every path under the run folder and all reads and writes (SPEC section 5.1).
public protocol InspectionStore: Sendable {
    /// Copies (never moves) the source into a new run folder and writes `state.json` with stage `.saved`.
    func createRun(copying source: URL, durationSeconds: Double) async throws -> RunState
    func state(for run: UUID) async throws -> RunState
    func save(_ state: RunState) async throws
    func write(_ data: Data, _ file: RunFile, run: UUID) async throws
    /// `nil` when the file does not exist.
    func read(_ file: RunFile, run: UUID) async throws -> Data?
    nonisolated func url(for file: RunFile, run: UUID) -> URL
    /// Newest first.
    func listRuns() async throws -> [RunState]
    /// Creates `r<N+1>/`, writes its `config.json`, bumps `state.revision`; older revisions stay untouched.
    func beginRevision(for run: UUID, config: GeminiRunConfig) async throws -> Int
}
