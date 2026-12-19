import Foundation

public struct GeminiFile: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case processing, active, failed
    }

    public var name: String
    public var uri: String
    public var mimeType: String?
    public var state: State
    /// The server's own explanation when the file is `failed`, if it gave one.
    public var failureMessage: String?

    public init(name: String, uri: String, mimeType: String? = nil, state: State, failureMessage: String? = nil) {
        self.name = name
        self.uri = uri
        self.mimeType = mimeType
        self.state = state
        self.failureMessage = failureMessage
    }
}

/// One HTTP exchange as the Playground shows it. The API key is masked.
public struct CallLog: Sendable, Equatable, Codable {
    public var method: String
    public var path: String
    public var redactedHeaders: [String: String]
    public var requestBody: Data
    /// `0` when no HTTP status is known (the call failed before or without one).
    public var statusCode: Int
    public var durationSeconds: Double
    /// Why the call failed, for a log written after a failure. `nil` for a call that succeeded.
    /// Always masked and short.
    public var errorMessage: String?

    public init(
        method: String,
        path: String,
        redactedHeaders: [String: String],
        requestBody: Data,
        statusCode: Int,
        durationSeconds: Double,
        errorMessage: String? = nil
    ) {
        self.method = method
        self.path = path
        self.redactedHeaders = redactedHeaders
        self.requestBody = requestBody
        self.statusCode = statusCode
        self.durationSeconds = durationSeconds
        self.errorMessage = errorMessage
    }
}

public struct GeminiResponse: Sendable {
    public var text: String
    public var rawJSON: Data
    public var log: CallLog

    public init(text: String, rawJSON: Data, log: CallLog) {
        self.text = text
        self.rawJSON = rawJSON
        self.log = log
    }
}

/// Adds credentials to a request. M1 sets `x-goog-api-key`; M3 could add a Bearer token.
public protocol RequestAuthorizer: Sendable {
    func authorize(_ request: URLRequest) async throws -> URLRequest
}

public struct APIKeyAuthorizer: RequestAuthorizer, CustomStringConvertible {
    public static let headerName = "x-goog-api-key"
    private let apiKey: String

    public init(apiKey: String) {
        self.apiKey = apiKey
    }

    public func authorize(_ request: URLRequest) async throws -> URLRequest {
        guard !apiKey.isEmpty else { throw GeminiError.missingKey }
        var request = request
        request.setValue(apiKey, forHTTPHeaderField: Self.headerName)
        return request
    }

    /// Never prints the key.
    public var description: String { "APIKeyAuthorizer(***)" }
}

public protocol GeminiClient: Sendable {
    /// Starts a resumable session and sends the bytes. Returns the file as finalized
    /// (usually `.processing`); poll with `file(named:)` or `waitUntilActive`.
    func uploadFile(at: URL, mimeType: String, displayName: String) async throws -> GeminiFile
    func file(named: String) async throws -> GeminiFile
    func generate(model: String, body: Data) async throws -> GeminiResponse
    func listModels() async throws -> [String]
}

extension GeminiClient {
    /// The file name plus the server's short message when it sent one: masked, collapsed to one
    /// line and cut at 200 characters.
    static func failureDetail(of file: GeminiFile) -> String {
        let raw = (file.failureMessage ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
        let message = String(Redactor.redact(text: raw).trimmingCharacters(in: .whitespaces).prefix(200))
        return message.isEmpty ? file.name : "\(file.name): \(message)"
    }

    /// Polls `file(named:)` until the file is active. Throws `.fileFailed` on failure and
    /// `.timedOut` once `timeout` worth of polling has passed. Elapsed time is counted in
    /// `pollEvery` steps, so an injected `sleep` makes this deterministic in tests.
    public func waitUntilActive(
        _ file: GeminiFile,
        pollEvery: Duration,
        timeout: Duration,
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> GeminiFile {
        var current = file
        var elapsed = Duration.zero
        while true {
            switch current.state {
            case .active: return current
            case .failed: throw GeminiError.fileFailed(Self.failureDetail(of: current))
            case .processing: break
            }
            guard elapsed < timeout else { throw GeminiError.timedOut }
            try await sleep(pollEvery)
            elapsed += pollEvery
            current = try await self.file(named: current.name)
        }
    }
}
