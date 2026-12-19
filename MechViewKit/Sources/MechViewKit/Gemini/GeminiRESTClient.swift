import Foundation

/// Gemini REST client over an injectable `HTTPTransport` (SPEC sections 5.1, 6).
/// The API key travels only in the authorizer's header, never in a URL.
public struct GeminiRESTClient: GeminiClient {
    public static let defaultBaseURL = URL(string: "https://generativelanguage.googleapis.com")!

    private static let apiVersion = "/v1beta"
    private static let maxRetries = 3
    private static let maxRetryAfterSeconds = 60.0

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
        // Never retried here: a retry would restart from byte 0 on a session that may have received
        // part of the file, and the server's answer to that is unverified. The pipeline's own retry
        // starts a fresh upload (no record has been saved yet at this point).
        let (data, _, _) = try await perform(finalize, authorize: false, uploadFile: url, retryTransient: false)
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
        guard let reply = try? JSONDecoder().decode(GenerateReply.self, from: data) else {
            throw GeminiError.malformedResponse
        }
        if let blockReason = reply.promptFeedback?.blockReason, !blockReason.isEmpty {
            throw GeminiError.blocked(blockReason)
        }
        let candidate = reply.candidates?.first
        let texts = (candidate?.content?.parts ?? []).filter { $0.thought != true }.compactMap(\.text)
        guard !texts.isEmpty else {
            if let finish = candidate?.finishReason, !finish.isEmpty, finish != "STOP" {
                throw GeminiError.blocked(finish)
            }
            throw GeminiError.malformedResponse
        }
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

    /// Sends with retry (429 and 5xx, up to 3 retries unless `retryTransient` is false) and maps
    /// failures to `GeminiError`.
    private func perform(
        _ original: URLRequest,
        authorize: Bool,
        uploadFile: URL? = nil,
        retryTransient: Bool = true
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
            if retryTransient && retryable && attempt < Self.maxRetries {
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

            let body = Self.snippet(data)
            switch status {
            // An invalid AI Studio key comes back as 400, not 401/403.
            case 400 where Self.isInvalidKey(data): throw GeminiError.unauthorized
            // A 403 or 404 about the uploaded file (gone, or owned by another key) is kept, with its
            // message, as `.fileUnavailable` so the service can drop the stale upload record. Any
            // other 403 is a key problem (or quota); any other 404 stays a plain HTTP error.
            case 403:
                switch Self.classify(data, body: body, status: status) {
                case .file: throw GeminiError.fileUnavailable(status, body)
                case .quota: throw GeminiError.quotaExhausted
                case .key, .other: throw GeminiError.unauthorized
                }
            case 404:
                if Self.classify(data, body: body, status: status) == .file {
                    throw GeminiError.fileUnavailable(status, body)
                }
                throw GeminiError.http(status, body)
            case 401: throw GeminiError.unauthorized
            case 429: throw GeminiError.quotaExhausted
            default: throw GeminiError.http(status, body)
            }
        }
    }

    private func makeLog(_ request: URLRequest, status: Int, seconds: Double) -> CallLog {
        var headers: [String: String] = [:]
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            headers[name.lowercased()] = value
        }
        headers = Redactor.redact(headers: headers)
        return CallLog(
            method: request.httpMethod ?? "GET",
            path: request.url?.path ?? "",
            redactedHeaders: headers,
            requestBody: request.httpBody ?? Data(),
            statusCode: status,
            durationSeconds: max(0, seconds)
        )
    }

    /// The first 500 characters of an error body with any key material masked. Redaction runs
    /// first so a key cut in half by the length limit cannot slip through unmasked.
    private static func snippet(_ data: Data) -> String {
        String(Redactor.redact(text: String(decoding: data, as: UTF8.self)).prefix(500))
    }

    private enum ErrorKind: Equatable { case file, key, quota, other }

    /// What a 403 or 404 body is about. The message mentioning a file is a positive signal; the
    /// error's `details[].reason` overrides it: a reason naming a key, service or access-token
    /// problem forces `.key` and a rate or quota reason forces `.quota`, even when the message says
    /// "file". Reasons naming a file are further positives. A generic reason changes nothing.
    private static func classify(_ data: Data, body: String, status: Int) -> ErrorKind {
        let error = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error
        let reasons = (error?.details ?? []).compactMap { $0.reason?.uppercased() }
        if reasons.contains(where: { $0.contains("RATE") || $0.contains("QUOTA") || $0.contains("EXHAUSTED") }) {
            return .quota
        }
        let keyMarkers = ["API_KEY", "CONSUMER_", "ACCESS_TOKEN", "SERVICE_DISABLED", "BLOCKED"]
        if reasons.contains(where: { reason in keyMarkers.contains { reason.contains($0) } }) { return .key }
        if reasons.contains(where: { $0.contains("FILE") }) { return .file }
        if status == 403 && reasons.contains(where: { $0.contains("NOT_FOUND") }) { return .file }
        // A 403 whose status is NOT_FOUND is about a missing resource. (A 404 always has that
        // status, so it says nothing there.)
        if status == 403 && error?.status?.uppercased() == "NOT_FOUND" { return .file }
        if body.localizedCaseInsensitiveContains("file") { return .file }
        return .other
    }

    /// True for the 400 body Gemini sends for a bad key: error `status` or `details[].reason`
    /// `API_KEY_INVALID`, or a message saying "API key not valid".
    private static func isInvalidKey(_ data: Data) -> Bool {
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data), let error = envelope.error {
            if error.status == "API_KEY_INVALID" { return true }
            if error.details?.contains(where: { $0.reason == "API_KEY_INVALID" }) == true { return true }
            if error.message?.localizedCaseInsensitiveContains("API key not valid") == true { return true }
            return false
        }
        return String(decoding: data, as: UTF8.self).localizedCaseInsensitiveContains("API key not valid")
    }
}

// MARK: - Wire shapes (finalize is wrapped, poll is not: two decoders)

private struct FileDTO: Decodable {
    var name: String
    var uri: String
    var mimeType: String?
    var state: String?
    var error: FileError?

    struct FileError: Decodable { var message: String? }

    var model: GeminiFile {
        let mapped: GeminiFile.State
        switch state?.uppercased() {
        case "ACTIVE": mapped = .active
        case "FAILED": mapped = .failed
        default: mapped = .processing
        }
        return GeminiFile(name: name, uri: uri, mimeType: mimeType, state: mapped, failureMessage: error?.message)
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
    struct Candidate: Decodable {
        var content: Content?
        var finishReason: String?
    }
    struct PromptFeedback: Decodable { var blockReason: String? }
    var candidates: [Candidate]?
    var promptFeedback: PromptFeedback?
}

private struct ErrorEnvelope: Decodable {
    struct Detail: Decodable { var reason: String? }
    struct Body: Decodable {
        var message: String?
        var status: String?
        var details: [Detail]?
    }
    var error: Body?
}

private struct ModelList: Decodable {
    struct Entry: Decodable { var name: String }
    var models: [Entry]?
}
