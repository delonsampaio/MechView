import Foundation
import Testing
@testable import MechViewKit

// MARK: - Fakes

private enum Step: Sendable {
    case response(Int, String, [String: String])
    case failure(URLError.Code)
}

private struct Recorded: Sendable {
    var request: URLRequest
    var isUpload: Bool
    var uploadFile: URL?
}

private actor ScriptedTransport: HTTPTransport {
    private var script: [Step]
    private(set) var recorded: [Recorded] = []

    init(_ script: [Step]) { self.script = script }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        recorded.append(Recorded(request: request, isUpload: false, uploadFile: nil))
        return try next(for: request)
    }

    func upload(_ request: URLRequest, fromFile: URL) async throws -> (Data, HTTPURLResponse) {
        recorded.append(Recorded(request: request, isUpload: true, uploadFile: fromFile))
        return try next(for: request)
    }

    private func next(for request: URLRequest) throws -> (Data, HTTPURLResponse) {
        guard !script.isEmpty else { throw URLError(.cannotConnectToHost) }
        switch script.removeFirst() {
        case .failure(let code):
            throw URLError(code)
        case .response(let status, let body, let headers):
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (Data(body.utf8), response)
        }
    }
}

private actor SleepRecorder {
    private(set) var delays: [Duration] = []
    func record(_ d: Duration) { delays.append(d) }
}

private let testKey = "AIzaSy-SECRET-TEST-KEY-123"
private let uploadSessionURL =
    "https://generativelanguage.googleapis.com/upload/v1beta/files?upload_id=abc123&upload_protocol=resumable"

private func makeClient(
    _ script: [Step],
    key: String = testKey
) -> (GeminiRESTClient, ScriptedTransport, SleepRecorder) {
    let transport = ScriptedTransport(script)
    let sleeps = SleepRecorder()
    let client = GeminiRESTClient(
        authorizer: APIKeyAuthorizer(apiKey: key),
        transport: transport,
        sleep: { await sleeps.record($0) }
    )
    return (client, transport, sleeps)
}

private func tempVideo(bytes: Int = 2048) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("mechview-test-\(UUID().uuidString).mp4")
    try Data(repeating: 7, count: bytes).write(to: url)
    return url
}

private let wrappedFile = """
{"file":{"name":"files/abc123","uri":"https://generativelanguage.googleapis.com/v1beta/files/abc123","mimeType":"video/mp4","state":"PROCESSING"}}
"""
private func plainFile(state: String) -> String {
    """
    {"name":"files/abc123","uri":"https://generativelanguage.googleapis.com/v1beta/files/abc123","mimeType":"video/mp4","state":"\(state)"}
    """
}
private let expectedProcessing = GeminiFile(
    name: "files/abc123",
    uri: "https://generativelanguage.googleapis.com/v1beta/files/abc123",
    mimeType: "video/mp4",
    state: .processing
)

private let startStep = Step.response(200, "{}", ["x-goog-upload-url": uploadSessionURL])
private func okReply(_ text: String = "hi") -> Step {
    .response(200, #"{"candidates":[{"content":{"parts":[{"text":"\#(text)"}]}}]}"#, [:])
}

private func header(_ r: URLRequest, _ name: String) -> String? {
    r.value(forHTTPHeaderField: name)
}

// MARK: - Tests

@Suite struct GeminiRESTClientTests {
    @Test func uploadStartsResumableSessionWithRequiredHeaders() async throws {
        let file = try tempVideo(bytes: 2048)
        defer { try? FileManager.default.removeItem(at: file) }
        let (client, transport, _) = makeClient([startStep, .response(200, wrappedFile, [:])])

        _ = try await client.uploadFile(at: file, mimeType: "video/mp4", displayName: "inspection.mp4")

        let first = await transport.recorded[0]
        #expect(first.request.httpMethod == "POST")
        #expect(first.request.url?.path == "/upload/v1beta/files")
        #expect(header(first.request, "X-Goog-Upload-Protocol") == "resumable")
        #expect(header(first.request, "X-Goog-Upload-Command") == "start")
        #expect(header(first.request, "X-Goog-Upload-Header-Content-Length") == "2048")
        #expect(header(first.request, "X-Goog-Upload-Header-Content-Type") == "video/mp4")
        #expect(header(first.request, "Content-Type") == "application/json")
        let body = try #require(first.request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: [String: String]])
        #expect(json == ["file": ["display_name": "inspection.mp4"]])

        // Session URL (lowercase header in the fake) is what the bytes go to.
        let second = await transport.recorded[1]
        #expect(second.isUpload)
        #expect(second.uploadFile == file)
        #expect(second.request.url?.absoluteString == uploadSessionURL)
        #expect(header(second.request, "X-Goog-Upload-Offset") == "0")
        #expect(header(second.request, "X-Goog-Upload-Command") == "upload, finalize")
    }

    @Test func missingUploadURLHeaderIsMalformed() async throws {
        let file = try tempVideo()
        defer { try? FileManager.default.removeItem(at: file) }
        let (client, _, _) = makeClient([.response(200, "{}", [:])])
        await #expect(throws: GeminiError.malformedResponse) {
            try await client.uploadFile(at: file, mimeType: "video/mp4", displayName: "x.mp4")
        }
    }

    @Test func finalizeDecodesWrappedFile() async throws {
        let file = try tempVideo()
        defer { try? FileManager.default.removeItem(at: file) }
        let (client, _, _) = makeClient([startStep, .response(200, wrappedFile, [:])])
        let result = try await client.uploadFile(at: file, mimeType: "video/mp4", displayName: "x.mp4")
        #expect(result == expectedProcessing)
    }

    @Test func pollDecodesUnwrappedFile() async throws {
        let (client, _, _) = makeClient([.response(200, plainFile(state: "PROCESSING"), [:])])
        let result = try await client.file(named: "files/abc123")
        #expect(result == expectedProcessing)
    }

    @Test func waitUntilActivePollsThenReturns() async throws {
        let (client, transport, _) = makeClient([
            .response(200, plainFile(state: "PROCESSING"), [:]),
            .response(200, plainFile(state: "ACTIVE"), [:]),
        ])
        let sleeps = SleepRecorder()
        let result = try await client.waitUntilActive(
            expectedProcessing, pollEvery: .seconds(2), timeout: .seconds(60),
            sleep: { await sleeps.record($0) })
        #expect(result.state == .active)
        #expect(await transport.recorded.count == 2)
        #expect(await sleeps.delays == [.seconds(2), .seconds(2)])
    }

    @Test func waitUntilActiveReturnsImmediatelyWhenAlreadyActive() async throws {
        let (client, transport, _) = makeClient([])
        var active = expectedProcessing
        active.state = .active
        let result = try await client.waitUntilActive(active, pollEvery: .seconds(1), timeout: .seconds(5))
        #expect(result == active)
        #expect(await transport.recorded.isEmpty)
    }

    @Test func failedStateThrowsFileFailed() async throws {
        let (client, _, _) = makeClient([.response(200, plainFile(state: "FAILED"), [:])])
        await #expect(throws: GeminiError.fileFailed("files/abc123")) {
            try await client.waitUntilActive(
                expectedProcessing, pollEvery: .seconds(1), timeout: .seconds(60), sleep: { _ in })
        }
    }

    @Test func neverActiveTimesOut() async throws {
        let processing = Step.response(200, plainFile(state: "PROCESSING"), [:])
        let (client, transport, _) = makeClient(Array(repeating: processing, count: 10))
        let sleeps = SleepRecorder()
        await #expect(throws: GeminiError.timedOut) {
            try await client.waitUntilActive(
                expectedProcessing, pollEvery: .seconds(5), timeout: .seconds(20),
                sleep: { await sleeps.record($0) })
        }
        #expect(await sleeps.delays.count == 4)
        #expect(await transport.recorded.count == 4)
    }

    @Test func keyGoesInHeaderNotURL() async throws {
        let file = try tempVideo()
        defer { try? FileManager.default.removeItem(at: file) }
        let (client, transport, _) = makeClient([
            startStep,
            .response(200, wrappedFile, [:]),
            .response(200, plainFile(state: "ACTIVE"), [:]),
            okReply(),
            .response(200, #"{"models":[]}"#, [:]),
        ])
        _ = try await client.uploadFile(at: file, mimeType: "video/mp4", displayName: "x.mp4")
        _ = try await client.file(named: "files/abc123")
        _ = try await client.generate(model: "gemini-4-hydrogen", body: Data("{}".utf8))
        _ = try await client.listModels()

        let recorded = await transport.recorded
        #expect(recorded.count == 5)
        for (index, item) in recorded.enumerated() {
            let url = try #require(item.request.url)
            #expect(url.host == "generativelanguage.googleapis.com")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(!query.contains { $0.name.lowercased() == "key" })
            #expect(!url.absoluteString.contains(testKey))
            if index == 1 {
                // Finalize to the X-Goog-Upload-URL omits the key (verified live in Task 11).
                #expect(header(item.request, "x-goog-api-key") == nil)
            } else {
                #expect(header(item.request, "x-goog-api-key") == testKey)
            }
        }
    }

    @Test func requestPathsAreCorrect() async throws {
        let (client, transport, _) = makeClient([
            .response(200, plainFile(state: "ACTIVE"), [:]),
            okReply(),
            .response(200, #"{"models":[]}"#, [:]),
        ])
        _ = try await client.file(named: "files/abc123")
        _ = try await client.generate(model: "gemini-4-hydrogen", body: Data("{}".utf8))
        _ = try await client.listModels()

        let r = await transport.recorded.map(\.request)
        #expect(r[0].httpMethod == "GET")
        #expect(r[0].url?.path == "/v1beta/files/abc123")
        #expect(r[1].httpMethod == "POST")
        #expect(r[1].url?.path == "/v1beta/models/gemini-4-hydrogen:generateContent")
        #expect(header(r[1], "Content-Type") == "application/json")
        #expect(r[1].httpBody == Data("{}".utf8))
        #expect(r[2].httpMethod == "GET")
        #expect(r[2].url?.path == "/v1beta/models")
    }

    @Test func retries429And5xxThenSucceeds() async throws {
        let (client, transport, sleeps) = makeClient([
            .response(429, "{}", ["Retry-After": "7"]),
            .response(503, "{}", [:]),
            .response(500, "{}", [:]),
            okReply("done"),
        ])
        let result = try await client.generate(model: "m", body: Data("{}".utf8))
        #expect(result.text == "done")
        #expect(await transport.recorded.count == 4)
        // Retry-After wins for the first retry; later retries use the doubling schedule.
        #expect(await sleeps.delays == [.seconds(7), .seconds(2), .seconds(4)])
    }

    @Test func uploadFinalizeIsNeverRetriedButOtherRequestsAre() async throws {
        let file = try tempVideo()
        defer { try? FileManager.default.removeItem(at: file) }
        for status in [429, 503] {
            let (client, transport, sleeps) = makeClient([
                startStep,
                .response(status, "{}", [:]),
                .response(200, wrappedFile, [:]), // would be the retry; must stay unused
            ])
            do {
                _ = try await client.uploadFile(at: file, mimeType: "video/mp4", displayName: "x.mp4")
                Issue.record("expected the finalize failure to be thrown (\(status))")
            } catch let error as GeminiError {
                #expect(error == (status == 429 ? .quotaExhausted : .http(503, "{}")))
            }
            let recorded = await transport.recorded
            #expect(recorded.count == 2, "start + one finalize, HTTP \(status)")
            #expect(recorded.filter(\.isUpload).count == 1)
            #expect(await sleeps.delays.isEmpty)
        }

        // The start request and generate keep the 3-retry policy.
        let (retrying, transport, sleeps) = makeClient([
            .response(503, "{}", [:]), startStep, .response(200, wrappedFile, [:]),
            .response(503, "{}", [:]), okReply("again"),
        ])
        _ = try await retrying.uploadFile(at: file, mimeType: "video/mp4", displayName: "x.mp4")
        #expect(try await retrying.generate(model: "m", body: Data("{}".utf8)).text == "again")
        #expect(await transport.recorded.count == 5)
        #expect(await sleeps.delays == [.seconds(1), .seconds(1)])
    }

    @Test func defaultRetryDelaysDoubleFromOneSecond() async throws {
        let (client, _, sleeps) = makeClient([
            .response(500, "{}", [:]),
            .response(500, "{}", [:]),
            .response(500, "{}", [:]),
            okReply(),
        ])
        _ = try await client.generate(model: "m", body: Data("{}".utf8))
        #expect(await sleeps.delays == [.seconds(1), .seconds(2), .seconds(4)])
    }

    @Test func malformedRetryAfterFallsBackAndHugeValuesAreClamped() async throws {
        let cases: [(String, Duration)] = [
            ("abc", .seconds(1)),
            ("-5", .seconds(1)),
            ("inf", .seconds(1)),
            ("infinity", .seconds(1)),
            ("nan", .seconds(1)),
            ("1e400", .seconds(1)),
            ("Wed, 21 Oct 2026 07:28:00 GMT", .seconds(1)),
            ("", .seconds(1)),
            ("99999", .seconds(60)),
            ("1e30", .seconds(60)),
            ("0", .seconds(0)),
            ("3", .seconds(3)),
        ]
        for (value, expected) in cases {
            let (client, _, sleeps) = makeClient([
                .response(429, "{}", ["Retry-After": value]),
                okReply(),
            ])
            _ = try await client.generate(model: "m", body: Data("{}".utf8))
            #expect(await sleeps.delays == [expected], "Retry-After \(value)")
        }
    }

    @Test func requestsCarryLongTimeoutAndTransportConfigMatches() async throws {
        let (client, transport, _) = makeClient([okReply()])
        _ = try await client.generate(model: "m", body: Data("{}".utf8))
        #expect(await transport.recorded[0].request.timeoutInterval == 300)

        let configuration = URLSessionTransport.makeConfiguration()
        #expect(configuration.timeoutIntervalForRequest == 300)
        #expect(configuration.timeoutIntervalForResource == 1800)
    }

    @Test func persistent429MapsToQuotaExhausted() async throws {
        let (client, transport, sleeps) = makeClient(Array(repeating: .response(429, "{}", [:]), count: 4))
        await #expect(throws: GeminiError.quotaExhausted) {
            try await client.generate(model: "m", body: Data("{}".utf8))
        }
        #expect(await transport.recorded.count == 4)
        #expect(await sleeps.delays.count == 3)
    }

    @Test func persistent5xxMapsToHTTPError() async throws {
        let (client, transport, _) = makeClient(
            Array(repeating: .response(503, "overloaded", [:]), count: 4))
        await #expect(throws: GeminiError.http(503, "overloaded")) {
            try await client.generate(model: "m", body: Data("{}".utf8))
        }
        #expect(await transport.recorded.count == 4)
    }

    @Test func unauthorizedMapsAndDoesNotRetry() async throws {
        for status in [401, 403] {
            let (client, transport, sleeps) = makeClient([.response(status, "{}", [:])])
            await #expect(throws: GeminiError.unauthorized) {
                try await client.generate(model: "m", body: Data("{}".utf8))
            }
            #expect(await transport.recorded.count == 1)
            #expect(await sleeps.delays.isEmpty)
        }
    }

    @Test func otherClientErrorsDoNotRetry() async throws {
        let (client, transport, _) = makeClient([.response(400, "bad schema", [:])])
        await #expect(throws: GeminiError.http(400, "bad schema")) {
            try await client.generate(model: "m", body: Data("{}".utf8))
        }
        #expect(await transport.recorded.count == 1)
    }

    @Test func urlTimeoutMapsToTimedOut() async throws {
        let (client, _, _) = makeClient([.failure(.timedOut)])
        await #expect(throws: GeminiError.timedOut) {
            try await client.generate(model: "m", body: Data("{}".utf8))
        }
    }

    @Test func emptyKeyThrowsMissingKeyWithoutNetwork() async throws {
        let (client, transport, _) = makeClient([okReply()], key: "")
        await #expect(throws: GeminiError.missingKey) {
            try await client.generate(model: "m", body: Data("{}".utf8))
        }
        #expect(await transport.recorded.isEmpty)
    }

    @Test func generateSkipsThoughtParts() async throws {
        let body = """
        {"candidates":[{"content":{"parts":[{"text":"private reasoning","thought":true},{"text":"Hello "},{"text":"world"}]}}]}
        """
        let (client, _, _) = makeClient([.response(200, body, [:])])
        let result = try await client.generate(model: "m", body: Data("{}".utf8))
        #expect(result.text == "Hello world")
    }

    @Test func generateWithoutTextIsMalformed() async throws {
        let bodies = [
            #"{}"#,
            #"{"candidates":[]}"#,
            #"{"candidates":[{"content":{"parts":[]},"finishReason":"STOP"}]}"#,
            #"{"candidates":[{"finishReason":"STOP"}]}"#,
        ]
        for body in bodies {
            let (client, _, _) = makeClient([.response(200, body, [:])])
            await #expect(throws: GeminiError.malformedResponse, "\(body)") {
                try await client.generate(model: "m", body: Data("{}".utf8))
            }
        }
    }

    @Test func promptBlockMapsToBlockedWithoutRawText() async throws {
        let body = #"{"promptFeedback":{"blockReason":"SAFETY","blockReasonMessage":"the secret raw explanation"}}"#
        let (client, _, _) = makeClient([.response(200, body, [:])])
        await #expect(throws: GeminiError.blocked("SAFETY")) {
            try await client.generate(model: "m", body: Data("{}".utf8))
        }
        let text = GeminiError.blocked("SAFETY").technicalDescription
        #expect(text.contains("SAFETY"))
        #expect(!text.contains("secret"))
    }

    @Test func nonStopFinishWithoutTextMapsToBlocked() async throws {
        for reason in ["SAFETY", "MAX_TOKENS", "RECITATION", "OTHER"] {
            // MAX_TOKENS can leave only thought parts behind.
            let body = """
            {"candidates":[{"content":{"parts":[{"text":"private reasoning","thought":true}]},"finishReason":"\(reason)"}]}
            """
            let (client, _, _) = makeClient([.response(200, body, [:])])
            await #expect(throws: GeminiError.blocked(reason)) {
                try await client.generate(model: "m", body: Data("{}".utf8))
            }
            let text = GeminiError.blocked(reason).technicalDescription
            #expect(text.contains(reason))
            #expect(!text.contains("private reasoning"))
        }
        // No content at all and a non-STOP finish.
        let (client, _, _) = makeClient([.response(200, #"{"candidates":[{"finishReason":"SAFETY"}]}"#, [:])])
        await #expect(throws: GeminiError.blocked("SAFETY")) {
            try await client.generate(model: "m", body: Data("{}".utf8))
        }
    }

    @Test func nonStopFinishWithTextStillReturnsTheText() async throws {
        let body = #"{"candidates":[{"content":{"parts":[{"text":"partial"}]},"finishReason":"MAX_TOKENS"}]}"#
        let (client, _, _) = makeClient([.response(200, body, [:])])
        #expect(try await client.generate(model: "m", body: Data("{}".utf8)).text == "partial")
    }

    @Test func invalidKeyReturnedAs400MapsToUnauthorized() async throws {
        let bodies = [
            #"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"API_KEY_INVALID","domain":"googleapis.com"}]}}"#,
            #"{"error":{"code":400,"message":"x","status":"INVALID_ARGUMENT","details":[{"reason":"API_KEY_INVALID"}]}}"#,
            #"{"error":{"code":400,"message":"x","status":"API_KEY_INVALID"}}"#,
            #"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key."}}"#,
            "API key not valid. Please pass a valid API key.",
        ]
        for body in bodies {
            let (client, transport, sleeps) = makeClient([.response(400, body, [:])])
            await #expect(throws: GeminiError.unauthorized, "\(body)") {
                try await client.generate(model: "m", body: Data("{}".utf8))
            }
            #expect(await transport.recorded.count == 1)
            #expect(await sleeps.delays.isEmpty)
        }
    }

    @Test func other400StaysHTTPError() async throws {
        let body = #"{"error":{"code":400,"message":"Invalid JSON payload","status":"INVALID_ARGUMENT","details":[{"reason":"BAD_FIELD"}]}}"#
        let (client, _, _) = makeClient([.response(400, body, [:])])
        await #expect(throws: GeminiError.http(400, body)) {
            try await client.generate(model: "m", body: Data("{}".utf8))
        }
    }

    @Test func forbiddenOnAFileIsFileUnavailableOtherForbiddenIsUnauthorized() async throws {
        let body = #"{"error":{"code":403,"message":"You do not have permission to access the File abc123 or it may not exist.","status":"PERMISSION_DENIED"}}"#
        let (client, _, _) = makeClient([.response(403, body, [:])])
        await #expect(throws: GeminiError.fileUnavailable(403, body)) {
            try await client.file(named: "files/abc123")
        }
        let (other, _, _) = makeClient([.response(403, #"{"error":{"code":403,"status":"PERMISSION_DENIED"}}"#, [:])])
        await #expect(throws: GeminiError.unauthorized) {
            try await other.generate(model: "m", body: Data("{}".utf8))
        }
    }

    @Test func reasonsOverrideTheWordFileOnlyForKeyAndQuotaProblems() async throws {
        // The message says "file", but the reason names a key, service or access problem: not a file error.
        let keyProblem = [
            #"{"error":{"code":403,"message":"Requests to this file API are blocked.","status":"PERMISSION_DENIED","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"API_KEY_SERVICE_BLOCKED"}]}}"#,
            #"{"error":{"code":403,"message":"API key not valid for File access.","status":"PERMISSION_DENIED","details":[{"reason":"API_KEY_INVALID"}]}}"#,
            #"{"error":{"code":403,"message":"The file service is disabled.","status":"PERMISSION_DENIED","details":[{"reason":"SERVICE_DISABLED"}]}}"#,
            #"{"error":{"code":403,"message":"Consumer cannot read the File.","status":"PERMISSION_DENIED","details":[{"reason":"CONSUMER_SUSPENDED"}]}}"#,
            #"{"error":{"code":403,"message":"Bad token for File.","status":"PERMISSION_DENIED","details":[{"reason":"ACCESS_TOKEN_EXPIRED"}]}}"#,
        ]
        for body in keyProblem {
            let (client, _, _) = makeClient([.response(403, body, [:])])
            await #expect(throws: GeminiError.unauthorized, "\(body)") {
                try await client.file(named: "files/abc123")
            }
        }
        let quota = #"{"error":{"code":403,"message":"File quota used up.","status":"PERMISSION_DENIED","details":[{"reason":"RATE_LIMIT_EXCEEDED"}]}}"#
        let (quotaClient, _, _) = makeClient([.response(403, quota, [:])])
        await #expect(throws: GeminiError.quotaExhausted) {
            try await quotaClient.file(named: "files/abc123")
        }
    }

    @Test func fileMessageStaysAPositiveSignalWhateverTheReason() async throws {
        // A file-gone 403 whose reason is generic (or unrelated) still counts as a file error.
        let fileProblem = [
            #"{"error":{"code":403,"message":"You do not have permission to access the File abc or it may not exist.","status":"PERMISSION_DENIED","details":[{"reason":"FORBIDDEN"}]}}"#,
            #"{"error":{"code":403,"message":"No access to File abc.","status":"PERMISSION_DENIED","details":[{"@type":"x"}]}}"#,
            #"{"error":{"code":403,"message":"No access to File abc.","status":"PERMISSION_DENIED"}}"#,
            // No file in the message: the status or a file/not-found reason says it.
            #"{"error":{"code":403,"message":"Resource is gone.","status":"NOT_FOUND"}}"#,
            #"{"error":{"code":403,"message":"Resource is gone.","status":"PERMISSION_DENIED","details":[{"reason":"FILE_NOT_ACCESSIBLE"}]}}"#,
            #"{"error":{"code":403,"message":"Resource is gone.","status":"PERMISSION_DENIED","details":[{"reason":"RESOURCE_NOT_FOUND"}]}}"#,
        ]
        for body in fileProblem {
            let (client, _, _) = makeClient([.response(403, body, [:])])
            await #expect(throws: GeminiError.fileUnavailable(403, body), "\(body)") {
                try await client.file(named: "files/abc123")
            }
        }
        // 403 with nothing about a file, generic reason or none, is a key problem.
        for body in [
            #"{"error":{"code":403,"message":"Permission denied.","status":"PERMISSION_DENIED","details":[{"reason":"FORBIDDEN"}]}}"#,
            #"{"error":{"code":403,"status":"PERMISSION_DENIED"}}"#,
        ] {
            let (client, _, _) = makeClient([.response(403, body, [:])])
            await #expect(throws: GeminiError.unauthorized, "\(body)") {
                try await client.generate(model: "m", body: Data("{}".utf8))
            }
        }
    }

    @Test func notFoundIsFileUnavailableOnlyWhenItIsAboutAFile() async throws {
        let model = #"{"error":{"code":404,"message":"models/x is not found","status":"NOT_FOUND"}}"#
        let (client, _, _) = makeClient([.response(404, model, [:])])
        await #expect(throws: GeminiError.http(404, model)) {
            try await client.generate(model: "x", body: Data("{}".utf8))
        }
        let file = #"{"error":{"code":404,"message":"File files/abc was not found","status":"NOT_FOUND"}}"#
        let (fileClient, _, _) = makeClient([.response(404, file, [:])])
        await #expect(throws: GeminiError.fileUnavailable(404, file)) {
            try await fileClient.generate(model: "x", body: Data("{}".utf8))
        }
    }

    @Test func failedFileCarriesTheServersShortMessageRedactedAndTruncated() async throws {
        let long = String(repeating: "x", count: 400)
        let message = "Video could not be decoded. key=\(testKey) \(long)"
        let body = #"{"name":"files/abc123","uri":"u","state":"FAILED","error":{"code":13,"message":"\#(message)"}}"#
        let (client, _, _) = makeClient([.response(200, body, [:])])
        do {
            _ = try await client.waitUntilActive(
                expectedProcessing, pollEvery: .seconds(1), timeout: .seconds(60), sleep: { _ in })
            Issue.record("expected an error")
        } catch let error as GeminiError {
            guard case .fileFailed(let detail) = error else { Issue.record("wrong error \(error)"); return }
            #expect(detail.hasPrefix("files/abc123: Video could not be decoded."))
            #expect(!detail.contains(testKey))
            #expect(detail.contains("key=***"))
            #expect(detail.count <= "files/abc123: ".count + 200)
        }
    }

    @Test func httpErrorSnippetIsRedacted() async throws {
        let body = "bad request to https://x.test/v1beta/files/a?key=\(testKey)&alt=json with \(testKey) and x-goog-api-key: \(testKey)"
        let (client, _, _) = makeClient([.response(418, body, [:])])
        do {
            _ = try await client.generate(model: "m", body: Data("{}".utf8))
            Issue.record("expected an error")
        } catch let error as GeminiError {
            guard case .http(418, let message) = error else { Issue.record("wrong error \(error)"); return }
            #expect(!message.contains(testKey))
            #expect(!message.contains("SECRET"))
            #expect(message.contains("alt=json"))
            #expect(!(error.errorDescription ?? "").contains(testKey))
            // The technical text is the one that carries the service's message, so it must stay key-free too.
            #expect(error.technicalDescription.contains("alt=json"))
            #expect(!error.technicalDescription.contains(testKey))
            #expect(!error.technicalDescription.contains("SECRET"))
        }
    }

    @Test func generateReturnsTextAndRawJSON() async throws {
        let raw = #"{"candidates":[{"content":{"parts":[{"text":"answer"}]}}],"usageMetadata":{"totalTokenCount":9}}"#
        let (client, _, _) = makeClient([.response(200, raw, [:])])
        let result = try await client.generate(model: "m", body: Data("{}".utf8))
        #expect(result.text == "answer")
        #expect(result.rawJSON == Data(raw.utf8))
    }

    @Test func callLogRedactsKeyAndCapturesTimings() async throws {
        let (client, _, _) = makeClient([okReply()])
        let requestBody = Data(#"{"contents":[]}"#.utf8)
        let result = try await client.generate(model: "gemini-4-hydrogen", body: requestBody)
        let log = result.log
        #expect(log.redactedHeaders["x-goog-api-key"] == "***")
        #expect(log.method == "POST")
        #expect(log.path == "/v1beta/models/gemini-4-hydrogen:generateContent")
        #expect(log.requestBody == requestBody)
        #expect(log.statusCode == 200)
        #expect(log.durationSeconds >= 0)
        // No field of the log carries the key.
        let flattened = [log.method, log.path, String(decoding: log.requestBody, as: UTF8.self)]
            + log.redactedHeaders.map { "\($0.key)=\($0.value)" }
        #expect(!flattened.joined().contains(testKey))
        #expect(!String(describing: log).contains(testKey))
    }

    @Test func listModelsStripsModelsPrefix() async throws {
        let body = #"{"models":[{"name":"models/gemini-4-hydrogen"},{"name":"models/gemini-3.5-flash-lite"}]}"#
        let (client, _, _) = makeClient([.response(200, body, [:])])
        let models = try await client.listModels()
        #expect(models == ["gemini-4-hydrogen", "gemini-3.5-flash-lite"])
    }

    @Test func errorDescriptionsAreReadableAndKeyFree() {
        let all: [GeminiError] = [
            .missingKey, .unauthorized, .quotaExhausted, .http(500, "boom"),
            .http(502, ""), .fileFailed("files/abc"), .fileUnavailable(403, "File gone"), .malformedResponse, .timedOut,
            .blocked("SAFETY"), .blocked("MAX_TOKENS"),
        ]
        for error in all {
            let text = error.errorDescription ?? ""
            #expect(!text.isEmpty)
            #expect(!text.contains(testKey))
            #expect(!(error.technicalDescription).contains(testKey))
            // Plain words for a mechanic: no status codes, no API jargon.
            for jargon in ["HTTP", "MAX_TOKENS", "AI Studio", "thinking level", "429", "401", "403", "boom", "File gone"] {
                #expect(!text.contains(jargon), "\(error): \(text)")
            }
        }
        #expect(GeminiError.missingKey.errorDescription
            == "MechView isn't set up to create reports yet. Add the Gemini API key in Secrets.xcconfig and rebuild.")
        #expect(GeminiError.unauthorized.errorDescription
            == "Couldn't connect to the report service. Try again later. Check the Gemini API key in Secrets.xcconfig.")
        #expect(GeminiError.quotaExhausted.errorDescription
            == "The report service is busy right now. Wait a minute and try again.")
        let couldntFinish = "Couldn't finish the report right now. Check your connection and try again."
        #expect(GeminiError.http(500, "boom").errorDescription == couldntFinish)
        #expect(GeminiError.http(502, "").errorDescription == couldntFinish)
        #expect(GeminiError.fileUnavailable(403, "File gone").errorDescription == couldntFinish)
        #expect(GeminiError.malformedResponse.errorDescription == couldntFinish)
        #expect(GeminiError.fileFailed("files/abc").errorDescription
            == "That video couldn't be processed. Try again or pick a different video.")
        #expect(GeminiError.timedOut.errorDescription == "The connection timed out. Check your internet and try again.")
        let blocked = "Couldn't build a report from this video. Try again or record a shorter walkaround."
        #expect(GeminiError.blocked("SAFETY").errorDescription == blocked)
        #expect(GeminiError.blocked("MAX_TOKENS").errorDescription == blocked)
        // The Playground's raw logs keep the technical detail.
        #expect(GeminiError.http(500, "boom").technicalDescription == "Gemini returned HTTP 500: boom")
        #expect(GeminiError.unauthorized.technicalDescription.contains("HTTP 401/403"))
        #expect(GeminiError.blocked("MAX_TOKENS").technicalDescription.contains("MAX_TOKENS"))
        #expect(String(describing: APIKeyAuthorizer(apiKey: testKey)) == "APIKeyAuthorizer(***)")
    }
}
