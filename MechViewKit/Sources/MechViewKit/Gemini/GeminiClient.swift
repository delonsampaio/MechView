import Foundation

public struct GeminiFile: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case processing, active, failed
    }

    public var name: String
    public var uri: String
    public var mimeType: String?
    public var state: State

    public init(name: String, uri: String, mimeType: String? = nil, state: State) {
        self.name = name
        self.uri = uri
        self.mimeType = mimeType
        self.state = state
    }
}

/// One HTTP exchange as the Playground shows it. The API key is masked.
public struct CallLog: Sendable, Equatable, Codable {
    public var method: String
    public var path: String
    public var redactedHeaders: [String: String]
    public var requestBody: Data
    public var statusCode: Int
    public var durationSeconds: Double

    public init(
        method: String,
        path: String,
        redactedHeaders: [String: String],
        requestBody: Data,
        statusCode: Int,
        durationSeconds: Double
    ) {
        self.method = method
        self.path = path
        self.redactedHeaders = redactedHeaders
        self.requestBody = requestBody
        self.statusCode = statusCode
        self.durationSeconds = durationSeconds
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
            case .failed: throw GeminiError.fileFailed(current.name)
            case .processing: break
            }
            guard elapsed < timeout else { throw GeminiError.timedOut }
            try await sleep(pollEvery)
            elapsed += pollEvery
            current = try await self.file(named: current.name)
        }
    }
}
