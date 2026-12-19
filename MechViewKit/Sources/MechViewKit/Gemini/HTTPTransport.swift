import Foundation

/// The network seam: tests script it, the app uses `URLSessionTransport`.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    func upload(_ request: URLRequest, fromFile: URL) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    /// Timeouts for Gemini calls. `timeoutIntervalForRequest` is the idle time with no
    /// bytes received, which is what a long `generateContent` (Pass 1 on a 1-3 minute
    /// video with thinking) hits, since no bytes arrive until the model finishes.
    /// `timeoutIntervalForResource` caps the whole transfer, including large uploads.
    /// `URLSession.shared` would give 60 s and 7 days, too short for generate.
    public static let requestTimeout: TimeInterval = 300
    public static let resourceTimeout: TimeInterval = 1800

    public static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        return configuration
    }

    public init(session: URLSession = URLSession(configuration: URLSessionTransport.makeConfiguration())) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        return (data, try Self.http(response))
    }

    public func upload(_ request: URLRequest, fromFile: URL) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.upload(for: request, fromFile: fromFile)
        return (data, try Self.http(response))
    }

    private static func http(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw GeminiError.malformedResponse }
        return http
    }
}
