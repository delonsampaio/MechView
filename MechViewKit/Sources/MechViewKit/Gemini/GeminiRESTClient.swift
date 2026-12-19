import Foundation

/// Gemini REST client over an injectable `HTTPTransport` (SPEC sections 5.1, 6).
/// The API key travels only in the authorizer's header, never in a URL.
public struct GeminiRESTClient: GeminiClient {
    public static let defaultBaseURL = URL(string: "https://generativelanguage.googleapis.com")!

    private static let apiVersion = "/v1beta"
    private static let maxRetries = 3
    private static let maxRetryAfterSeconds = 60.0
    /// Header names whose values are masked in `CallLog`.
    private static let secretHeaders: Set<String> = ["x-goog-api-key", "authorization", "proxy-authorization"]

    private let baseURL: URL
    private let authorizer: any RequestAuthorizer
    private let transport: any HTTPTransport
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(
        baseURL: URL = GeminiRESTClient.defaultBaseURL,
        authorizer: any RequestAuthorizer,
        transport: any HTTPTransport,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.baseURL = baseURL
        self.authorizer = authorizer
        self.transport = transport
        self.sleep = sleep
    }

    // MARK: GeminiClient

    public func uploadFile(at url: URL, mimeType: String, displayName: String) async throws -> GeminiFile {
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0

        // Step 1: start the resumable session.
        var start = URLRequest(url: try endpoint("/upload\(Self.apiVersion)/files"))
        start.httpMethod = "POST"
        start.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        start.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
        start.setValue(String(size), forHTTPHeaderField: "X-Goog-Upload-Header-Content-Length")
        start.setValue(mimeType, forHTTPHeaderField: "X-Goog-Upload-Header-Content-Type")
        start.setValue("application/json", forHTTPHeaderField: "Content-Type")
        start.httpBody = try JSONSerialization.data(
            withJSONObject: ["file": ["display_name": displayName]], options: [.sortedKeys])
        let (_, startResponse, _) = try await perform(start, authorize: true)
        // HTTPURLResponse header lookup is case-insensitive.
        guard let sessionString = startResponse.value(forHTTPHeaderField: "X-Goog-Upload-URL"),
              let sessionURL = URL(string: sessionString) else {
            throw GeminiError.malformedResponse
        }

        // Step 2: send the bytes and finalize. Omits the API key (the session URL carries
        // its own upload_id); the plan is to verify this live and add the header if rejected.
        var finalize = URLRequest(url: sessionURL)
        finalize.httpMethod = "POST"
        finalize.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
        finalize.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")
        let (data, _, _) = try await perform(finalize, authorize: false, uploadFile: url)
        do {
            return try JSONDecoder().decode(WrappedFile.self, from: data).file.model
        } catch {
            throw GeminiError.malformedResponse
        }
    }

    public func file(named name: String) async throws -> GeminiFile {
        var request = URLRequest(url: try endpoint("\(Self.apiVersion)/\(name)"))
        request.httpMethod = "GET"
        let (data, _, _) = try await perform(request, authorize: true)
        do {
            return try JSONDecoder().decode(FileDTO.self, from: data).model
        } catch {
            throw GeminiError.malformedResponse
        }
    }

    public func generate(model: String, body: Data) async throws -> GeminiResponse {
        var request = URLRequest(url: try endpoint("\(Self.apiVersion)/models/\(model):generateContent"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, _, log) = try await perform(request, authorize: true)
        guard let reply = try? JSONDecoder().decode(GenerateReply.self, from: data),
              let parts = reply.candidates?.first?.content?.parts else {
            throw GeminiError.malformedResponse
        }
        let texts = parts.filter { $0.thought != true }.compactMap(\.text)
        guard !texts.isEmpty else { throw GeminiError.malformedResponse }
        return GeminiResponse(text: texts.joined(), rawJSON: data, log: log)
    }

    public func listModels() async throws -> [String] {
        var request = URLRequest(url: try endpoint(
            "\(Self.apiVersion)/models", query: [URLQueryItem(name: "pageSize", value: "1000")]))
        request.httpMethod = "GET"
        let (data, _, _) = try await perform(request, authorize: true)
        guard let list = try? JSONDecoder().decode(ModelList.self, from: data) else {
            throw GeminiError.malformedResponse
        }
        return (list.models ?? []).map { $0.name.hasPrefix("models/") ? String($0.name.dropFirst(7)) : $0.name }
    }

    // MARK: Plumbing

    private func endpoint(_ path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw GeminiError.malformedResponse
        }
        var prefix = components.path
        while prefix.hasSuffix("/") { prefix.removeLast() }
        components.path = prefix + path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw GeminiError.malformedResponse }
        return url
    }

    /// Sends with retry (429 and 5xx, up to 3 retries) and maps failures to `GeminiError`.
    private func perform(
        _ original: URLRequest,
        authorize: Bool,
        uploadFile: URL? = nil
    ) async throws -> (Data, HTTPURLResponse, CallLog) {
        var request = authorize ? try await authorizer.authorize(original) : original
        // A request's own timeoutInterval (default 60 s) can override the session's, so set it
        // explicitly: generateContent sends no bytes until the model finishes.
        request.timeoutInterval = URLSessionTransport.requestTimeout
        let started = ContinuousClock.now
        var attempt = 0
        while true {
            let data: Data
            let response: HTTPURLResponse
            do {
                if let uploadFile {
                    (data, response) = try await transport.upload(request, fromFile: uploadFile)
                } else {
                    (data, response) = try await transport.send(request)
                }
            } catch let error as URLError where error.code == .timedOut {
                throw GeminiError.timedOut
            }

            let status = response.statusCode
            if (200..<300).contains(status) {
                let elapsed = ContinuousClock.now - started
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                return (data, response, makeLog(request, status: status, seconds: seconds))
            }

            let retryable = status == 429 || (500..<600).contains(status)
            if retryable && attempt < Self.maxRetries {
                let fallback = Duration.seconds(1 << attempt)
                // Seconds only; non-numeric, negative or non-finite values (including HTTP-dates)
                // fall back to the doubling schedule, and huge values are clamped.
                let retryAfter = response.value(forHTTPHeaderField: "Retry-After")
                    .flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                    .flatMap { $0.isFinite && $0 >= 0 ? Duration.seconds(min($0, Self.maxRetryAfterSeconds)) : nil }
                try await sleep(retryAfter ?? fallback)
                attempt += 1
                continue
            }

            switch status {
            case 401, 403: throw GeminiError.unauthorized
            case 429: throw GeminiError.quotaExhausted
            default: throw GeminiError.http(status, Self.snippet(data))
            }
        }
    }

    private func makeLog(_ request: URLRequest, status: Int, seconds: Double) -> CallLog {
        var headers: [String: String] = [:]
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            let key = name.lowercased()
            headers[key] = Self.secretHeaders.contains(key) ? "***" : value
        }
        return CallLog(
            method: request.httpMethod ?? "GET",
            path: request.url?.path ?? "",
            redactedHeaders: headers,
            requestBody: request.httpBody ?? Data(),
            statusCode: status,
            durationSeconds: max(0, seconds)
        )
    }

    private static func snippet(_ data: Data) -> String {
        String(String(decoding: data, as: UTF8.self).prefix(500))
    }
}

// MARK: - Wire shapes (finalize is wrapped, poll is not: two decoders)

private struct FileDTO: Decodable {
    var name: String
    var uri: String
    var mimeType: String?
    var state: String?

    var model: GeminiFile {
        let mapped: GeminiFile.State
        switch state?.uppercased() {
        case "ACTIVE": mapped = .active
        case "FAILED": mapped = .failed
        default: mapped = .processing
        }
        return GeminiFile(name: name, uri: uri, mimeType: mimeType, state: mapped)
    }
}

private struct WrappedFile: Decodable {
    var file: FileDTO
}

private struct GenerateReply: Decodable {
    struct Part: Decodable {
        var text: String?
        var thought: Bool?
    }
    struct Content: Decodable { var parts: [Part]? }
    struct Candidate: Decodable { var content: Content? }
    var candidates: [Candidate]?
}

private struct ModelList: Decodable {
    struct Entry: Decodable { var name: String }
    var models: [Entry]?
}
