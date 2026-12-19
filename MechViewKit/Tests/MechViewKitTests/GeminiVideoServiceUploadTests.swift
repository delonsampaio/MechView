import Foundation
import Testing
@testable import MechViewKit

/// Scriptable `GeminiClient` that counts calls. `file(named:)` answers from `fileResponses`
/// in order, then falls back to an active file.
private actor FakeGeminiClient: GeminiClient {
    private(set) var uploadCount = 0
    private(set) var fileCount = 0
    private var uploadResult: GeminiFile
    private var fileResponses: [Result<GeminiFile, Error>]

    init(
        uploadResult: GeminiFile = GeminiFile(name: "files/abc", uri: "https://example.test/files/abc", mimeType: "video/mp4", state: .processing),
        fileResponses: [Result<GeminiFile, Error>] = []
    ) {
        self.uploadResult = uploadResult
        self.fileResponses = fileResponses
    }

    func setFileResponses(_ responses: [Result<GeminiFile, Error>]) {
        fileResponses = responses
    }

    func uploadFile(at: URL, mimeType: String, displayName: String) async throws -> GeminiFile {
        uploadCount += 1
        return uploadResult
    }

    func file(named name: String) async throws -> GeminiFile {
        fileCount += 1
        if !fileResponses.isEmpty {
            return try fileResponses.removeFirst().get()
        }
        return GeminiFile(name: name, uri: uploadResult.uri, mimeType: "video/mp4", state: .active)
    }

    func generate(model: String, body: Data) async throws -> GeminiResponse { throw GeminiError.malformedResponse }
    func listModels() async throws -> [String] { [] }
}

private struct PollBoom: Error {}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private struct Fixture {
    let store: FileInspectionStore
    let run: UUID
    let compressedURL: URL

    init() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MechViewUploadTests-\(UUID().uuidString)")
        store = FileInspectionStore(root: root)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("src-\(UUID().uuidString).mov")
        try Data([1, 2, 3]).write(to: source)
        var state = try await store.createRun(copying: source, durationSeconds: 30)
        state.stage = .compressed
        try await store.save(state)
        run = state.id
        compressedURL = store.url(for: .compressed, run: state.id)
    }

    func service(_ client: GeminiClient, at date: Date = t0) -> GeminiVideoService {
        GeminiVideoService(client: client, store: store, now: { date }, sleep: { _ in })
    }
}

@Suite struct GeminiVideoServiceUploadTests {
    @Test func firstUploadLeavesRunUploadedAndActive() async throws {
        let f = try await Fixture()
        let client = FakeGeminiClient()
        let record = try await f.service(client).ensureUpload(run: f.run, compressedURL: f.compressedURL)

        #expect(record.isActive)
        #expect(record.uploadedAt == t0)
        #expect(record.name == "files/abc")
        let state = try await f.store.state(for: f.run)
        #expect(state.stage == .uploaded)
        #expect(state.upload == record)
        #expect(state.failedStage == nil)
        #expect(await client.uploadCount == 1)
    }

    @Test func freshUploadIsReusedNoSecondUpload() async throws {
        let f = try await Fixture()
        let client = FakeGeminiClient()
        let first = try await f.service(client).ensureUpload(run: f.run, compressedURL: f.compressedURL)
        let polls = await client.fileCount
        let second = try await f.service(client, at: t0.addingTimeInterval(3600))
            .ensureUpload(run: f.run, compressedURL: f.compressedURL)

        #expect(second == first)
        #expect(await client.uploadCount == 1)
        #expect(await client.fileCount == polls)
    }

    @Test func staleUploadIsReuploaded() async throws {
        let f = try await Fixture()
        let client = FakeGeminiClient()
        _ = try await f.service(client).ensureUpload(run: f.run, compressedURL: f.compressedURL)
        let later = t0.addingTimeInterval(47 * 3600 + 1)
        let second = try await f.service(client, at: later).ensureUpload(run: f.run, compressedURL: f.compressedURL)

        #expect(await client.uploadCount == 2)
        #expect(second.uploadedAt == later)
        #expect(second.isActive)
        let state = try await f.store.state(for: f.run)
        #expect(state.upload == second)
        #expect(state.stage == .uploaded)
    }

    @Test func uploadRecordSavedBeforePolling() async throws {
        let f = try await Fixture()
        let client = FakeGeminiClient(fileResponses: [.failure(PollBoom())])

        await #expect(throws: PollBoom.self) {
            _ = try await f.service(client).ensureUpload(run: f.run, compressedURL: f.compressedURL)
        }
        let crashed = try await f.store.state(for: f.run)
        #expect(crashed.stage == .uploading)
        #expect(crashed.upload?.name == "files/abc")
        #expect(crashed.upload?.isActive == false)
        #expect(await client.uploadCount == 1)

        let record = try await f.service(client).ensureUpload(run: f.run, compressedURL: f.compressedURL)
        #expect(record.isActive)
        #expect(await client.uploadCount == 1)
        let resumed = try await f.store.state(for: f.run)
        #expect(resumed.stage == .uploaded)
        #expect(resumed.upload == record)
    }

    @Test func failedFileSurfacesAsGeminiError() async throws {
        let f = try await Fixture()
        let failed = GeminiFile(name: "files/abc", uri: "u", mimeType: "video/mp4", state: .failed)
        let client = FakeGeminiClient(fileResponses: [.success(failed)])

        await #expect(throws: GeminiError.fileFailed("files/abc")) {
            _ = try await f.service(client).ensureUpload(run: f.run, compressedURL: f.compressedURL)
        }
        let state = try await f.store.state(for: f.run)
        #expect(state.stage == .failed)
        #expect(state.failedStage == .uploading)
        #expect(state.failureMessage?.isEmpty == false)
        #expect(state.upload == nil)
    }

    @Test func retryAfterFailedFileUploadsAgain() async throws {
        let f = try await Fixture()
        let failed = GeminiFile(name: "files/abc", uri: "u", mimeType: "video/mp4", state: .failed)
        let client = FakeGeminiClient(fileResponses: [.success(failed)])
        _ = try? await f.service(client).ensureUpload(run: f.run, compressedURL: f.compressedURL)

        let record = try await f.service(client).ensureUpload(run: f.run, compressedURL: f.compressedURL)
        #expect(record.isActive)
        #expect(await client.uploadCount == 2)
        let state = try await f.store.state(for: f.run)
        #expect(state.stage == .uploaded)
        #expect(state.failedStage == nil)
        #expect(state.failureMessage == nil)
    }

    @Test func savedRecordMissingOnServerIsUploadedAgainOnce() async throws {
        for status in [403, 404] {
            let f = try await Fixture()
            // A crash left a fresh record that was never polled to active.
            try await f.store.update(f.run) {
                $0.stage = .uploading
                $0.upload = UploadRecord(
                    name: "files/gone", uri: "https://example.test/files/gone", mimeType: "video/mp4",
                    uploadedAt: t0, isActive: false)
            }
            let client = FakeGeminiClient(fileResponses: [.failure(GeminiError.http(status, "File not found"))])

            let record = try await f.service(client).ensureUpload(run: f.run, compressedURL: f.compressedURL)

            #expect(await client.uploadCount == 1, "HTTP \(status)")
            #expect(record.name == "files/abc")
            #expect(record.isActive)
            let state = try await f.store.state(for: f.run)
            #expect(state.upload == record)
            #expect(state.stage == .uploaded)
        }
    }

    @Test func otherPollErrorsKeepTheSavedRecord() async throws {
        let f = try await Fixture()
        try await f.store.update(f.run) {
            $0.stage = .uploading
            $0.upload = UploadRecord(
                name: "files/gone", uri: "u", mimeType: "video/mp4", uploadedAt: t0, isActive: false)
        }
        let client = FakeGeminiClient(fileResponses: [.failure(GeminiError.http(500, "boom"))])
        await #expect(throws: GeminiError.http(500, "boom")) {
            _ = try await f.service(client).ensureUpload(run: f.run, compressedURL: f.compressedURL)
        }
        #expect(await client.uploadCount == 0)
        #expect(try await f.store.state(for: f.run).upload?.name == "files/gone")
    }
}
