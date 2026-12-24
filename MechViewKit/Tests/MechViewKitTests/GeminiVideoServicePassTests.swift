import Foundation
import Testing
@testable import MechViewKit

// MARK: - Fakes

/// Counts in-flight `generate` calls so tests can assert the concurrency cap.
private actor GenerateTracker {
    private(set) var current = 0
    private(set) var maxConcurrent = 0
    private(set) var total = 0

    func begin() {
        current += 1
        total += 1
        maxConcurrent = max(maxConcurrent, current)
    }

    func end() { current -= 1 }
}

/// `GeminiClient` whose `generate` and `uploadFile` run closures supplied by the test.
private struct ScriptedClient: GeminiClient {
    let tracker = GenerateTracker()
    let reply: @Sendable (Data) async throws -> String
    let onUpload: @Sendable () async -> Void
    let logPath: String
    let logHeaders: [String: String]

    init(
        onUpload: @escaping @Sendable () async -> Void = {},
        logPath: String = "/test",
        logHeaders: [String: String] = [:],
        reply: @escaping @Sendable (Data) async throws -> String = { _ in "{}" }
    ) {
        self.reply = reply
        self.onUpload = onUpload
        self.logPath = logPath
        self.logHeaders = logHeaders
    }

    func uploadFile(at: URL, mimeType: String, displayName: String) async throws -> GeminiFile {
        await onUpload()
        return GeminiFile(name: "files/abc", uri: "https://example.test/files/abc", mimeType: "video/mp4", state: .processing)
    }

    func file(named name: String) async throws -> GeminiFile {
        GeminiFile(name: name, uri: "https://example.test/files/abc", mimeType: "video/mp4", state: .active)
    }

    func generate(model: String, body: Data) async throws -> GeminiResponse {
        await tracker.begin()
        do {
            let text = try await reply(body)
            await tracker.end()
            let log = CallLog(method: "POST", path: logPath, redactedHeaders: logHeaders, requestBody: body, statusCode: 200, durationSeconds: 1.5)
            return GeminiResponse(text: text, rawJSON: Data(), log: log)
        } catch {
            await tracker.end()
            throw error
        }
    }

    func listModels() async throws -> [String] { [] }
}

/// A store whose atomic state update always fails; everything else is the real store.
private struct UpdateFailingStore: InspectionStore {
    struct Failure: Error {}
    let base: FileInspectionStore

    func createRun(copying source: URL, durationSeconds: Double) async throws -> RunState {
        try await base.createRun(copying: source, durationSeconds: durationSeconds)
    }
    func state(for run: UUID) async throws -> RunState { try await base.state(for: run) }
    func save(_ state: RunState) async throws { try await base.save(state) }
    func update(_ run: UUID, _ change: @Sendable (inout RunState) -> Void) async throws -> RunState {
        throw Failure()
    }
    func write(_ data: Data, _ file: RunFile, run: UUID) async throws { try await base.write(data, file, run: run) }
    func read(_ file: RunFile, run: UUID) async throws -> Data? { try await base.read(file, run: run) }
    nonisolated func url(for file: RunFile, run: UUID) -> URL { base.url(for: file, run: run) }
    func listRuns() async throws -> [RunState] { try await base.listRuns() }
    func removeDerivedFiles(revision: Int, run: UUID) async throws {
        try await base.removeDerivedFiles(revision: revision, run: run)
    }
    func beginRevision(for run: UUID, config: GeminiRunConfig) async throws -> Int {
        try await base.beginRevision(for: run, config: config)
    }
}

private actor FrameRecorder {
    private(set) var calls: [Double] = []
    func record(_ t: Double) { calls.append(t) }
}

/// Returns `frame@<t>` bytes so a test can tell which timestamp a JPEG came from.
private struct FakeFrames: FrameProviding {
    let durationSeconds: Double
    let recorder = FrameRecorder()
    var yields = 0
    /// Timestamps whose extraction throws.
    var failing: Set<Double> = []

    init(durationSeconds: Double = 30, yields: Int = 0, failing: Set<Double> = []) {
        self.durationSeconds = durationSeconds
        self.yields = yields
        self.failing = failing
    }

    struct ExtractionFailed: Error {}

    func jpegFrame(atSeconds t: Double) async throws -> Data {
        await recorder.record(t)
        if failing.contains(t) { throw ExtractionFailed() }
        for _ in 0..<yields { await Task.yield() }
        return Self.bytes(at: t)
    }

    static func bytes(at t: Double) -> Data { Data("frame@\(t)".utf8) }
}

/// The timestamp encoded in the JPEG that a Pass 2 request body carries.
private func frameTimestamp(in body: Data) -> Double {
    guard
        let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
        let contents = root["contents"] as? [[String: Any]],
        let parts = contents.first?["parts"] as? [[String: Any]],
        let inline = parts.compactMap({ $0["inlineData"] as? [String: Any] }).first,
        let b64 = inline["data"] as? String,
        let data = Data(base64Encoded: b64),
        let text = String(data: data, encoding: .utf8),
        let t = Double(text.dropFirst("frame@".count))
    else { return -999 }
    return t
}

private let located = #"{"found":true,"box_2d":[100,200,300,400],"label":"part"}"#
private let notLocated = #"{"found":false,"box_2d":null}"#
private let box = NormalizedBox(array: [100, 200, 300, 400])!

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func finding(
    _ id: String, t: Double, severity: Severity = .red, category: FindingCategory = .safety
) -> Finding {
    Finding(
        id: id, component: "part \(id)", severity: severity, category: category, timestampSeconds: t,
        techTranscript: "transcript", customerSummary: "summary", visualTargetHint: "hint \(id)")
}

private struct Fixture {
    let store: FileInspectionStore
    let run: UUID
    let revision: Int
    let config = GeminiRunConfig()

    init(duration: Double = 30, withUpload: Bool = true) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MechViewPassTests-\(UUID().uuidString)")
        store = FileInspectionStore(root: root)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("src-\(UUID().uuidString).mov")
        try Data([1, 2, 3]).write(to: source)
        var state = try await store.createRun(copying: source, durationSeconds: duration)
        state.stage = .uploaded
        if withUpload {
            state.upload = UploadRecord(
                name: "files/abc", uri: "https://example.test/files/abc", mimeType: "video/mp4",
                uploadedAt: t0, isActive: true)
        }
        try await store.save(state)
        run = state.id
        revision = try await store.beginRevision(for: state.id, config: GeminiRunConfig())
    }

    func service(_ client: GeminiClient) -> GeminiVideoService {
        GeminiVideoService(client: client, store: store, now: { t0 }, sleep: { _ in })
    }

    func pass2File(_ id: String) async throws -> [String: Any]? {
        guard let data = try await store.read(.pass2(revision, id), run: run) else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func frameBytes(_ id: String) async throws -> Data? {
        try await store.read(.frame(revision, id), run: run)
    }
}

private func pass1Reply(_ findings: [String]) -> String {
    #"{"findings":[\#(findings.joined(separator: ","))]}"#
}

private func rawFinding(
    id: String = "x", severity: String, category: String = "safety", t: Double,
    extra: String = ""
) -> String {
    """
    {"id":"\(id)","component":"c-\(severity)-\(t)","severity":"\(severity)","category":"\(category)",\
    "timestamp_seconds":\(t),"tech_transcript":"tt","customer_summary":"cs","visual_target_hint":"vh"\(extra)}
    """
}

// MARK: - Pass 1

@Suite struct GeminiVideoServicePass1Tests {
    @Test func pass1ReturnsSortedFindingsWithClientIDs() async throws {
        let f = try await Fixture(duration: 30)
        let text = pass1Reply([
            rawFinding(id: "f1", severity: "green", category: "maintenance", t: 20),
            rawFinding(id: "f1", severity: "red", t: 5),
            rawFinding(id: "f1", severity: "yellow", category: "reliability", t: 999),
        ])
        let client = ScriptedClient(reply: { _ in text })
        let result = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: f.config)

        #expect(result.map(\.severity) == [.red, .yellow, .green])
        #expect(Set(result.map(\.id)) == ["f1", "f2", "f3"])
        // IDs follow timestamp order: red@5 = f1, green@20 = f2, yellow@999 clamped to 30 = f3.
        #expect(result.map(\.id) == ["f1", "f3", "f2"])
        #expect(result.map(\.timestampSeconds) == [5, 30, 20])

        let data = try #require(try await f.store.read(.pass1(f.revision), run: f.run))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["rawResponse", "findings", "dropped"])
        #expect(json["rawResponse"] as? String == text)
        #expect((json["findings"] as? [Any])?.count == 3)

        let state = try await f.store.state(for: f.run)
        #expect(state.stage == .pass1Done)
        #expect(state.findingCount == 3)
        #expect(state.worstSeverity == .red)
    }

    @Test func pass1EmptyFindingsReturnsEmptyAndWritesFile() async throws {
        let f = try await Fixture()
        let client = ScriptedClient(reply: { _ in #"{"findings":[]}"# })
        let result = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: f.config)

        #expect(result.isEmpty)
        let data = try #require(try await f.store.read(.pass1(f.revision), run: f.run))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((json["findings"] as? [Any])?.isEmpty == true)
        #expect((json["dropped"] as? [Any])?.isEmpty == true)
        let state = try await f.store.state(for: f.run)
        #expect(state.stage == .pass1Done)
        #expect(state.findingCount == 0)
        #expect(state.worstSeverity == nil)
    }

    @Test func pass1KeepsTheSpokenMileageOnTheRun() async throws {
        let f = try await Fixture()
        let said = ScriptedClient(reply: { _ in #"{"findings":[],"odometer":"88120"}"# })
        _ = try await f.service(said).runPass1(run: f.run, revision: f.revision, config: f.config)
        #expect(try await f.store.state(for: f.run).spokenOdometer == "88120")

        let seen = ScriptedClient(reply: { _ in
            #"{"findings":[],"odometer_shown":"88121","odometer_timestamp_seconds":999}"#
        })
        _ = try await f.service(seen).runPass1(run: f.run, revision: f.revision, config: f.config)
        let state = try await f.store.state(for: f.run)
        #expect(state.shownOdometer == "88121")
        #expect(state.odometerSeconds == 999, "The frame reader clamps it to the video")

        let silent = ScriptedClient(reply: { _ in #"{"findings":[],"odometer":null}"# })
        _ = try await f.service(silent).runPass1(run: f.run, revision: f.revision, config: f.config)
        #expect(try await f.store.state(for: f.run).spokenOdometer == nil)
    }

    @Test func pass1PersistsTheRedactedCallLog() async throws {
        let key = "AIzaSy-SECRET-TEST-KEY-123"
        let f = try await Fixture()
        var config = f.config
        config.systemInstruction = "Remember \(key) and x-goog-api-key: \(key)"
        let client = ScriptedClient(
            logPath: "/v1beta/models/\(config.modelID):generateContent",
            logHeaders: ["x-goog-api-key": key, "content-type": "application/json"],
            reply: { _ in #"{"findings":[]}"# })
        _ = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: config)

        let data = try #require(try await f.store.read(.pass1Call(f.revision), run: f.run))
        #expect(!String(decoding: data, as: UTF8.self).contains(key))
        let log = try JSONDecoder().decode(CallLog.self, from: data)
        #expect(log.method == "POST")
        #expect(log.path == "/v1beta/models/\(config.modelID):generateContent")
        #expect(log.statusCode == 200)
        #expect(log.durationSeconds == 1.5)
        #expect(log.redactedHeaders["x-goog-api-key"] == "***")
        #expect(log.redactedHeaders["content-type"] == "application/json")
        let body = String(decoding: log.requestBody, as: UTF8.self)
        #expect(!body.contains(key))
        #expect(body.contains("systemInstruction"))
    }

    @Test func removingDerivedFilesAlsoRemovesThePass1CallLog() async throws {
        let f = try await Fixture()
        let client = ScriptedClient(reply: { _ in #"{"findings":[]}"# })
        _ = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: f.config)
        #expect(try await f.store.read(.pass1Call(f.revision), run: f.run) != nil)
        try await f.store.removeDerivedFiles(revision: f.revision, run: f.run)
        #expect(try await f.store.read(.pass1Call(f.revision), run: f.run) == nil)
        #expect(try await f.store.read(.pass1(f.revision), run: f.run) != nil)
    }

    @Test func pass1RecordsDroppedFindings() async throws {
        let f = try await Fixture()
        let text = pass1Reply([
            rawFinding(severity: "green", category: "maintenance", t: 1),
            #"{"component":"broken"}"#,
        ])
        let client = ScriptedClient(reply: { _ in text })
        let result = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: f.config)

        #expect(result.count == 1)
        let data = try #require(try await f.store.read(.pass1(f.revision), run: f.run))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let dropped = try #require(json["dropped"] as? [[String: Any]])
        #expect(dropped.count == 1)
        #expect(dropped[0]["index"] as? Int == 1)
        #expect((dropped[0]["reason"] as? String)?.isEmpty == false)
    }

    @Test func pass1FindingsRoundTripThroughPass1Json() async throws {
        let f = try await Fixture()
        let text = pass1Reply([
            rawFinding(severity: "red", t: 4.5, extra: #","measured_value":"2 mm","dtc_codes":["P0301","C0035"]"#),
            rawFinding(severity: "green", category: "maintenance", t: 12),
        ])
        let client = ScriptedClient(reply: { _ in text })
        let result = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: f.config)

        let data = try #require(try await f.store.read(.pass1(f.revision), run: f.run))
        let decoded = try Pass1Decoder.decode(data)
        #expect(decoded.findings == result)
        #expect(decoded.findings.first?.dtcCodes == ["P0301", "C0035"])
        #expect(decoded.findings.first?.measuredValue == "2 mm")

        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let first = try #require((json["findings"] as? [[String: Any]])?.first)
        for key in ["timestamp_seconds", "tech_transcript", "customer_summary", "visual_target_hint", "measured_value", "dtc_codes"] {
            #expect(first[key] != nil, "missing snake_case key \(key)")
        }
        #expect(first["timestampSeconds"] == nil)
    }

    @Test func rerunningPass1InSameRevisionRemovesStaleDerivedFilesAndRewritesConfig() async throws {
        let f = try await Fixture()
        let text = pass1Reply([rawFinding(id: "f1", severity: "red", t: 5)])
        let client = ScriptedClient(reply: { body in
            body.range(of: Data("inlineData".utf8)) != nil ? located : text
        })
        let service = f.service(client)
        let findings = try await service.runPass1(run: f.run, revision: f.revision, config: f.config)
        _ = try await service.runPass2(
            run: f.run, revision: f.revision, findings: findings, config: f.config, frames: FakeFrames())
        // Files that belong to the first Pass 1 of this revision.
        try await f.store.write(Data("annotated".utf8), .annotated(f.revision, "f1"), run: f.run)
        try await f.store.write(Data("report".utf8), .report(f.revision), run: f.run)
        #expect(try await f.pass2File("f1") != nil)
        #expect(try await f.frameBytes("f1") != nil)
        let callsBefore = await client.tracker.total

        // Pass 1 is lost (or redone on resume), then runs again with another model.
        try FileManager.default.removeItem(at: f.store.url(for: .pass1(f.revision), run: f.run))
        var other = f.config
        other.modelID = "gemini-4-other"
        let again = try await service.runPass1(run: f.run, revision: f.revision, config: other)

        #expect(try await f.pass2File("f1") == nil)
        #expect(try await f.frameBytes("f1") == nil)
        #expect(try await f.store.read(.annotated(f.revision, "f1"), run: f.run) == nil)
        #expect(try await f.store.read(.report(f.revision), run: f.run) == nil)
        #expect(try await f.store.read(.pass1(f.revision), run: f.run) != nil)
        let configData = try #require(try await f.store.read(.config(f.revision), run: f.run))
        #expect(try JSONDecoder().decode(GeminiRunConfig.self, from: configData).modelID == "gemini-4-other")

        // Pass 2 now makes fresh calls instead of reusing the stale result.
        let afterPass1 = await client.tracker.total
        #expect(afterPass1 == callsBefore + 1)
        _ = try await service.runPass2(
            run: f.run, revision: f.revision, findings: again, config: other, frames: FakeFrames())
        #expect(await client.tracker.total == afterPass1 + 1)
    }

    @Test func pass1RejectedFileClearsUploadRecordAndRethrows() async throws {
        for status in [403, 404] {
            let f = try await Fixture()
            let error = GeminiError.fileUnavailable(status, "File files/abc does not exist or you do not have permission")
            let client = ScriptedClient(reply: { _ in throw error })
            await #expect(throws: error) {
                _ = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: f.config)
            }
            #expect(try await f.store.state(for: f.run).upload == nil, "HTTP \(status)")
        }
    }

    @Test func pass1TrustsTheClientsClassificationNotTheMessageText() async throws {
        // A plain `.http` 403 or 404 that mentions a file is not something the client called a file error.
        let cases: [GeminiError] = [
            .http(403, "File files/abc does not exist or you do not have permission"),
            .http(404, "File not found"),
            .unauthorized,
        ]
        for error in cases {
            let f = try await Fixture()
            let client = ScriptedClient(reply: { _ in throw error })
            await #expect(throws: error) {
                _ = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: f.config)
            }
            #expect(try await f.store.state(for: f.run).upload != nil, "\(error)")
        }
    }

    @Test func failedCallIsLoggedBeforeTheUploadRecordIsClearedAndAStateFailureKeepsTheRealError() async throws {
        let f = try await Fixture()
        let store = UpdateFailingStore(base: f.store)
        let error = GeminiError.fileUnavailable(403, "File files/abc is gone")
        let client = ScriptedClient(reply: { _ in throw error })
        let service = GeminiVideoService(client: client, store: store, now: { t0 }, sleep: { _ in })
        // The state update fails, yet the caller still sees the client's error, and the log is on disk.
        await #expect(throws: error) {
            _ = try await service.runPass1(run: f.run, revision: f.revision, config: f.config)
        }
        let data = try #require(try await f.store.read(.pass1Call(f.revision), run: f.run))
        let log = try JSONDecoder().decode(CallLog.self, from: data)
        #expect(log.statusCode == 403)
        #expect(log.errorMessage?.contains("HTTP 403") == true)
    }

    @Test func pass1ErrorsNotAboutTheFileKeepTheUploadRecord() async throws {
        let cases: [GeminiError] = [
            .http(404, "models/gemini-x is not found for API version v1beta"),
            .http(500, "File processing error"),
            .quotaExhausted,
        ]
        for error in cases {
            let f = try await Fixture()
            let client = ScriptedClient(reply: { _ in throw error })
            await #expect(throws: error) {
                _ = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: f.config)
            }
            #expect(try await f.store.state(for: f.run).upload != nil, "\(error)")
        }
    }

    @Test func failedPass1StillKeepsTheRedactedCallLog() async throws {
        let f = try await Fixture()
        let error = GeminiError.http(500, "backend failed for key=AIzaSyFAKEKEY1234567890 try later")
        let client = ScriptedClient(reply: { _ in throw error })
        await #expect(throws: error) {
            _ = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: f.config)
        }
        let data = try #require(try await f.store.read(.pass1Call(f.revision), run: f.run))
        let log = try JSONDecoder().decode(CallLog.self, from: data)
        #expect(log.method == "POST")
        #expect(log.path == "/v1beta/models/\(f.config.modelID):generateContent")
        #expect(log.statusCode == 500)
        #expect(log.redactedHeaders["x-goog-api-key"] == nil)
        #expect(String(decoding: log.requestBody, as: UTF8.self).contains("systemInstruction"))
        let message = try #require(log.errorMessage)
        #expect(message.contains("HTTP 500"))
        #expect(!message.contains("AIzaSyFAKEKEY1234567890"))
        #expect(!String(decoding: data, as: UTF8.self).contains("AIzaSyFAKEKEY1234567890"))
        // A failed call is not a Pass 1 result.
        #expect(try await f.store.read(.pass1(f.revision), run: f.run) == nil)
    }

    @Test func failedPass1WithoutAStatusLogsZeroAndTheReason() async throws {
        let f = try await Fixture()
        let client = ScriptedClient(reply: { _ in throw GeminiError.timedOut })
        await #expect(throws: GeminiError.timedOut) {
            _ = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: f.config)
        }
        let log = try JSONDecoder().decode(
            CallLog.self, from: try #require(try await f.store.read(.pass1Call(f.revision), run: f.run)))
        #expect(log.statusCode == 0)
        #expect(log.errorMessage == GeminiError.timedOut.technicalDescription)
    }

    @Test func unreadablePass1ReplyKeepsTheRealCallLog() async throws {
        let f = try await Fixture()
        let client = ScriptedClient(logPath: "/real/path", logHeaders: ["x-goog-api-key": "***"], reply: { _ in "not json" })
        await #expect(throws: (any Error).self) {
            _ = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: f.config)
        }
        let log = try JSONDecoder().decode(
            CallLog.self, from: try #require(try await f.store.read(.pass1Call(f.revision), run: f.run)))
        #expect(log.path == "/real/path")
        #expect(log.statusCode == 200)
        #expect(log.durationSeconds == 1.5)
        #expect(log.errorMessage != nil)
        #expect(try await f.store.read(.pass1(f.revision), run: f.run) == nil)
    }

    @Test func pass1WithoutActiveUploadThrows() async throws {
        let f = try await Fixture(withUpload: false)
        let client = ScriptedClient(reply: { _ in #"{"findings":[]}"# })
        await #expect(throws: GeminiVideoServiceError.uploadNotReady) {
            _ = try await f.service(client).runPass1(run: f.run, revision: f.revision, config: f.config)
        }
        #expect(await client.tracker.total == 0)
    }
}

// MARK: - Pass 2

@Suite struct GeminiVideoServicePass2Tests {
    @Test func pass2WritesUsedFrameAndResultPerFinding() async throws {
        let f = try await Fixture()
        let frames = FakeFrames()
        // t = 10: the t and t+1 frames miss, the t-1 frame hits.
        let client = ScriptedClient(reply: { body in frameTimestamp(in: body) == 9 ? located : notLocated })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision, findings: [finding("f1", t: 10)], config: f.config, frames: frames)

        #expect(outcomes == [Pass2Outcome(findingID: "f1", box: box, usedTimestamp: 9, errorMessage: nil)])
        #expect(try await f.frameBytes("f1") == FakeFrames.bytes(at: 9))
        let file = try #require(try await f.pass2File("f1"))
        #expect(file["usedTimestamp"] as? Double == 9)
        #expect(file["box_2d"] as? [Int] == [100, 200, 300, 400])
        #expect(file["found"] as? Bool == true)
        #expect(file["error"] == nil)
        #expect(try await f.store.state(for: f.run).stage == .pass2Done)
    }

    @Test func pass2FallbackTriesPlusThenMinusOneSecond() async throws {
        let f = try await Fixture(duration: 30)
        let frames = FakeFrames()
        let client = ScriptedClient(reply: { body in frameTimestamp(in: body) == 9 ? located : notLocated })
        _ = try await f.service(client).runPass2(
            run: f.run, revision: f.revision, findings: [finding("f1", t: 10)], config: f.config, frames: frames)
        #expect(await frames.recorder.calls == [10, 11, 9])
    }

    @Test func pass2FallbackSkipsTimestampsThatClampOntoTriedBuckets() async throws {
        let f = try await Fixture(duration: 30)
        let frames = FakeFrames()
        let client = ScriptedClient(reply: { _ in notLocated })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision,
            findings: [finding("f1", t: 0), finding("f2", t: 30)], config: GeminiRunConfig(pass2Concurrency: 1), frames: frames)

        // t = 0: t-1 clamps to 0 (tried). t = 30: t+1 clamps to 30 (tried).
        #expect(await frames.recorder.calls == [0, 1, 30, 29])
        #expect(await client.tracker.total == 4)
        // Never located: no box, no error, no throw; the frame kept is the one at t.
        #expect(outcomes.map(\.box) == [nil, nil])
        #expect(outcomes.map(\.errorMessage) == [nil, nil])
        #expect(outcomes.map(\.usedTimestamp) == [0, 30])
        #expect(try await f.frameBytes("f2") == FakeFrames.bytes(at: 30))
        let file = try #require(try await f.pass2File("f1"))
        #expect(file["found"] as? Bool == false)
        #expect(file["box_2d"] == nil)
        #expect(file["error"] == nil)
    }

    @Test func fallbackExtractionFailureSkipsCandidate() async throws {
        let f = try await Fixture()
        let frames = FakeFrames(failing: [11])
        let client = ScriptedClient(reply: { body in frameTimestamp(in: body) == 9 ? located : notLocated })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision, findings: [finding("f1", t: 10)], config: f.config, frames: frames)

        #expect(outcomes == [Pass2Outcome(findingID: "f1", box: box, usedTimestamp: 9, errorMessage: nil)])
        #expect(await frames.recorder.calls == [10, 11, 9])
        #expect(try await f.frameBytes("f1") == FakeFrames.bytes(at: 9))
        #expect(try await f.pass2File("f1")?["error"] == nil)
    }

    @Test func allFallbackExtractionsFailingIsNotLocatedWithoutError() async throws {
        let f = try await Fixture()
        let frames = FakeFrames(failing: [11, 9])
        let client = ScriptedClient(reply: { _ in notLocated })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision, findings: [finding("f1", t: 10)], config: f.config, frames: frames)

        #expect(outcomes == [Pass2Outcome(findingID: "f1", box: nil, usedTimestamp: 10, errorMessage: nil)])
        #expect(try await f.frameBytes("f1") == FakeFrames.bytes(at: 10))
        let file = try #require(try await f.pass2File("f1"))
        #expect(file["found"] as? Bool == false)
        #expect(file["error"] == nil)
        #expect(try await f.store.state(for: f.run).stage == .pass2Done)
    }

    @Test func extractionFailureAtFirstTimestampStillRecordsError() async throws {
        let f = try await Fixture()
        let frames = FakeFrames(failing: [10])
        let client = ScriptedClient(reply: { _ in located })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision, findings: [finding("f1", t: 10)], config: f.config, frames: frames)

        #expect(outcomes[0].box == nil)
        #expect(outcomes[0].errorMessage?.isEmpty == false)
        #expect(await client.tracker.total == 0)
        #expect(await frames.recorder.calls == [10])
        #expect(try await f.pass2File("f1")?["error"] as? String != nil)
        #expect(try await f.store.state(for: f.run).stage == .uploaded)
    }

    /// Task 17 B3: an error that is not a `GeminiError` can carry anything (a URL with `?key=`); the text
    /// written to `pass2/<id>.json` and returned in the outcome must be redacted.
    @Test func pass2NonGeminiErrorTextIsRedactedOnDiskAndInTheOutcome() async throws {
        struct Leaky: LocalizedError {
            var errorDescription: String? { "request to https://x.test/up?key=AIzaSyFAKEKEY1234567890 failed, Bearer abc.DEF-123" }
        }
        let f = try await Fixture()
        let client = ScriptedClient(reply: { _ in throw Leaky() })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision, findings: [finding("f1", t: 10)], config: f.config, frames: FakeFrames(failing: []))

        let message = try #require(outcomes[0].errorMessage)
        #expect(!message.contains("AIzaSyFAKEKEY1234567890"))
        #expect(!message.contains("abc.DEF-123"))
        #expect(message.contains("***"))
        let raw = try #require(try await f.store.read(.pass2(f.revision, "f1"), run: f.run))
        let onDisk = String(decoding: raw, as: UTF8.self)
        #expect(!onDisk.contains("AIzaSyFAKEKEY1234567890"))
        #expect(!onDisk.contains("abc.DEF-123"))
        #expect(try await f.pass2File("f1")?["error"] as? String == message)
    }

    /// A `GeminiError` keeps its own (already key-free) text.
    @Test func pass2GeminiErrorTextIsKeptAsIs() async throws {
        let f = try await Fixture()
        let client = ScriptedClient(reply: { _ in throw GeminiError.timedOut })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision, findings: [finding("f1", t: 10)], config: f.config, frames: FakeFrames(failing: []))
        #expect(outcomes[0].errorMessage == GeminiError.timedOut.technicalDescription)
    }

    @Test func pass2SkipsOnlyCleanlyCompletedResults() async throws {
        let f = try await Fixture()
        func put(_ id: String, _ json: String) async throws {
            try await f.store.write(Data(json.utf8), .pass2(f.revision, id), run: f.run)
        }
        try await put("f1", #"{"usedTimestamp":3,"box_2d":[100,200,300,400],"found":true}"#)
        try await put("f2", #"{"usedTimestamp":4,"found":false}"#)
        try await put("f3", #"{"usedTimestamp":5,"found":false,"error":"Gemini returned HTTP 500."}"#)
        // A clean result is only reused together with its frame.
        try await f.store.write(FakeFrames.bytes(at: 3), .frame(f.revision, "f1"), run: f.run)
        try await f.store.write(FakeFrames.bytes(at: 4), .frame(f.revision, "f2"), run: f.run)

        let frames = FakeFrames()
        let client = ScriptedClient(reply: { _ in located })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision,
            findings: [finding("f1", t: 3), finding("f2", t: 4), finding("f3", t: 5)],
            config: f.config, frames: frames)

        #expect(await client.tracker.total == 1)
        #expect(await frames.recorder.calls == [5])
        #expect(outcomes[0] == Pass2Outcome(findingID: "f1", box: box, usedTimestamp: 3, errorMessage: nil))
        #expect(outcomes[1] == Pass2Outcome(findingID: "f2", box: nil, usedTimestamp: 4, errorMessage: nil))
        #expect(outcomes[2] == Pass2Outcome(findingID: "f3", box: box, usedTimestamp: 5, errorMessage: nil))
        let retried = try #require(try await f.pass2File("f3"))
        #expect(retried["error"] == nil)
        #expect(retried["found"] as? Bool == true)
    }

    @Test func cleanPass2ResultWithoutItsFrameIsRedone() async throws {
        let f = try await Fixture()
        for id in ["f1", "f2"] {
            try await f.store.write(
                Data(#"{"usedTimestamp":3,"box_2d":[100,200,300,400],"found":true}"#.utf8),
                .pass2(f.revision, id), run: f.run)
        }
        // Only f1 still has its frame (f2's was lost, for example by a half-finished cleanup).
        try await f.store.write(FakeFrames.bytes(at: 3), .frame(f.revision, "f1"), run: f.run)

        let frames = FakeFrames()
        let client = ScriptedClient(reply: { _ in located })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision, findings: [finding("f1", t: 3), finding("f2", t: 6)],
            config: f.config, frames: frames)

        #expect(await client.tracker.total == 1)
        #expect(await frames.recorder.calls == [6])
        #expect(outcomes.allSatisfy { $0.box == box })
        #expect(try await f.frameBytes("f2") == FakeFrames.bytes(at: 6))
        #expect(try await f.frameBytes("f1") == FakeFrames.bytes(at: 3))
    }

    @Test func twoFindingsSameBucketExtractFrameOnce() async throws {
        let f = try await Fixture()
        let frames = FakeFrames(yields: 10)
        let client = ScriptedClient(reply: { _ in located })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision,
            findings: [finding("f1", t: 14.52), finding("f2", t: 14.54)],
            config: GeminiRunConfig(pass2Concurrency: 2), frames: frames)

        #expect(await frames.recorder.calls.count == 1)
        #expect(outcomes.allSatisfy { $0.box == box })
        #expect(try await f.frameBytes("f1") == f.frameBytes("f2"))
        #expect(try await f.frameBytes("f1") != nil)
    }

    @Test func pass2RespectsConcurrencyCap() async throws {
        let f = try await Fixture()
        let frames = FakeFrames()
        let client = ScriptedClient(reply: { _ in
            for _ in 0..<50 { await Task.yield() }
            return located
        })
        let findings = (1...5).map { finding("f\($0)", t: Double($0) * 4) }
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision, findings: findings,
            config: GeminiRunConfig(pass2Concurrency: 2), frames: frames)

        #expect(await client.tracker.maxConcurrent <= 2)
        #expect(await client.tracker.total == 5)
        #expect(outcomes.map(\.findingID) == ["f1", "f2", "f3", "f4", "f5"])
        #expect(outcomes.allSatisfy { $0.box == box })
    }

    @Test func pass2CancellationStopsRemainingWork() async throws {
        let f = try await Fixture()
        let frames = FakeFrames()
        let gate = Gate()
        let client = ScriptedClient(reply: { _ in
            await gate.wait()
            return located
        })
        let service = f.service(client)
        let findings = (1...5).map { finding("f\($0)", t: Double($0) * 4) }
        let (run, revision, config) = (f.run, f.revision, GeminiRunConfig(pass2Concurrency: 1))
        let task = Task {
            try await service.runPass2(run: run, revision: revision, findings: findings, config: config, frames: frames)
        }
        while await client.tracker.total == 0 { await Task.yield() }
        task.cancel()
        await gate.open()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await client.tracker.total == 1)
        #expect(try await f.pass2File("f2") == nil)
    }

    @Test func transportCancellationIsCancellationNotAFindingError() async throws {
        let f = try await Fixture()
        let client = ScriptedClient(reply: { _ in throw URLError(.cancelled) })
        await #expect(throws: CancellationError.self) {
            _ = try await f.service(client).runPass2(
                run: f.run, revision: f.revision, findings: [finding("f1", t: 10)],
                config: f.config, frames: FakeFrames())
        }
        // Nothing was persisted as a finding error, and the run did not advance.
        #expect(try await f.pass2File("f1") == nil)
        #expect(try await f.store.state(for: f.run).stage == .uploaded)
    }

    @Test func cancelledPass2WithNoFindingsDoesNotAdvanceRun() async throws {
        let f = try await Fixture()
        let gate = Gate()
        let service = f.service(ScriptedClient())
        let (run, revision, config) = (f.run, f.revision, f.config)
        let task = Task {
            await gate.wait()
            return try await service.runPass2(
                run: run, revision: revision, findings: [], config: config, frames: FakeFrames())
        }
        task.cancel()
        await gate.open()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try await f.store.state(for: f.run).stage == .uploaded)
    }

    @Test func pass2ErrorForOneFindingDoesNotLoseOthers() async throws {
        let f = try await Fixture()
        let frames = FakeFrames()
        let client = ScriptedClient(reply: { body in
            if frameTimestamp(in: body) == 8 { throw GeminiError.http(500, "boom") }
            return located
        })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision,
            findings: [finding("f1", t: 4), finding("f2", t: 8), finding("f3", t: 12)],
            config: f.config, frames: frames)

        #expect(outcomes.map(\.findingID) == ["f1", "f2", "f3"])
        #expect(outcomes[0].box == box && outcomes[0].errorMessage == nil)
        #expect(outcomes[2].box == box && outcomes[2].errorMessage == nil)
        #expect(outcomes[1].box == nil)
        #expect(outcomes[1].errorMessage?.contains("500") == true)
        let file = try #require(try await f.pass2File("f2"))
        #expect(file["found"] as? Bool == false)
        #expect((file["error"] as? String)?.contains("500") == true)
        #expect(try await f.pass2File("f1")?["error"] == nil)
        // A run with an errored finding is not finished: the stage stays put so a retry resumes.
        #expect(try await f.store.state(for: f.run).stage == .uploaded)
    }

    @Test func pass2UndecodableReplyIsNotFoundForThatFindingOnly() async throws {
        let f = try await Fixture()
        let frames = FakeFrames()
        let client = ScriptedClient(reply: { body in
            switch frameTimestamp(in: body) {
            case 4: return #"{"box_2d":[100,200,300,400]}"#
            case 8: return #"{"found":"yes","box_2d":"nope"}"#
            case 12: return "not json at all"
            case 15...17: return #"{"found":false,"box_2d":[100,200,300,400]}"#
            default: return located
            }
        })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision,
            findings: [finding("f1", t: 4), finding("f2", t: 8), finding("f3", t: 12), finding("f4", t: 16), finding("f5", t: 20)],
            config: f.config, frames: frames)

        for i in 0..<3 {
            #expect(outcomes[i].box == nil)
            #expect(outcomes[i].errorMessage?.isEmpty == false)
        }
        // found:false with a valid box is still "not located", and is not an error.
        #expect(outcomes[3].box == nil)
        #expect(outcomes[3].errorMessage == nil)
        #expect(outcomes[4].box == box)
        let file = try #require(try await f.pass2File("f1"))
        #expect(file["found"] as? Bool == false)
        #expect(file["error"] as? String != nil)
        #expect(try await f.pass2File("f4")?["box_2d"] == nil)
    }

    @Test func oddTimestampsClampBeforeExtraction() async throws {
        let f = try await Fixture(duration: 30)
        let frames = FakeFrames(durationSeconds: 30)
        let client = ScriptedClient(reply: { _ in located })
        let outcomes = try await f.service(client).runPass2(
            run: f.run, revision: f.revision,
            findings: [finding("f1", t: -3), finding("f2", t: .nan), finding("f3", t: 999)],
            config: GeminiRunConfig(pass2Concurrency: 1), frames: frames)

        // -3 and NaN both clamp to 0, so the two share one 0.1 s bucket and one extraction.
        #expect(await frames.recorder.calls == [0, 30])
        #expect(outcomes.map(\.usedTimestamp) == [0, 0, 30])
        #expect(outcomes.allSatisfy { $0.box == box })
    }
}

// MARK: - State-clobber rule

@Suite struct GeminiVideoServiceStateTests {
    @Test func uploadKeepsUnrelatedStateFields() async throws {
        let f = try await Fixture(withUpload: false)
        var state = try await f.store.state(for: f.run)
        state.findingCount = 4
        try await f.store.save(state)
        let revision = try await f.store.state(for: f.run).revision
        let store = f.store
        let run = f.run

        // Another writer changes the state while the upload is in flight.
        let client = ScriptedClient(onUpload: {
            var mid = try! await store.state(for: run)
            mid.worstSeverity = .yellow
            try! await store.save(mid)
        })
        _ = try await f.service(client).ensureUpload(run: f.run, compressedURL: f.store.url(for: .compressed, run: f.run))

        let after = try await f.store.state(for: f.run)
        #expect(after.findingCount == 4)
        #expect(after.revision == revision)
        #expect(after.worstSeverity == .yellow)
        #expect(after.stage == .uploaded)
        #expect(after.upload?.isActive == true)
    }
}

/// One-shot latch for tests that need a call to stay in flight.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
