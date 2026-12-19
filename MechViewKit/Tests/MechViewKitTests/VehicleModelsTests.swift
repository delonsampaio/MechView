import Foundation
import Testing
@testable import MechViewKit

// MARK: - Fakes (the pipeline test fakes are file-private, so the privacy test carries its own)

private actor RequestRecorder {
    private(set) var bodies: [Data] = []
    func record(_ body: Data) { bodies.append(body) }
}

private struct RecordingClient: GeminiClient {
    let recorder = RequestRecorder()

    func uploadFile(at: URL, mimeType: String, displayName: String) async throws -> GeminiFile {
        GeminiFile(name: "files/abc", uri: "https://example.test/files/abc", mimeType: "video/mp4", state: .processing)
    }

    func file(named name: String) async throws -> GeminiFile {
        GeminiFile(name: name, uri: "https://example.test/files/abc", mimeType: "video/mp4", state: .active)
    }

    func generate(model: String, body: Data) async throws -> GeminiResponse {
        await recorder.record(body)
        let isPass2 = String(decoding: body, as: UTF8.self).contains("inlineData")
        let text = isPass2
            ? #"{"found":true,"box_2d":[100,200,300,400],"label":"part"}"#
            : #"{"findings":[{"id":"x","component":"pads","severity":"red","category":"safety","timestamp_seconds":5,"tech_transcript":"tt","customer_summary":"cs","visual_target_hint":"vh"}]}"#
        let log = CallLog(method: "POST", path: "/test", redactedHeaders: [:], requestBody: body, statusCode: 200, durationSeconds: 0)
        return GeminiResponse(text: text, rawJSON: Data(), log: log)
    }

    func listModels() async throws -> [String] { [] }
}

private struct NoopCompressor: VideoCompressing {
    func compress(original: URL, to: URL) async throws { try Data("compressed".utf8).write(to: to) }
}

private struct FakeFrames: FrameProviding {
    let durationSeconds: Double = 30
    func jpegFrame(atSeconds t: Double) async throws -> Data { Data("frame@\(t)".utf8) }
}

private struct FakeFrameFactory: FrameSourceFactory {
    func frames(for originalURL: URL) async throws -> FrameProviding { FakeFrames() }
}

private struct PassThroughAnnotator: Annotating {
    func annotate(frameJPEG: Data, box: NormalizedBox?, severity: Severity) async throws -> Data { frameJPEG }
}

// MARK: - Helpers

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let sampleVIN = "1HGCM82633A004352"

private func makeStore() -> FileInspectionStore {
    FileInspectionStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("MechViewVehicleTests-\(UUID().uuidString)"))
}

private func makeRun(in store: FileInspectionStore) async throws -> UUID {
    let source = FileManager.default.temporaryDirectory.appendingPathComponent("src-\(UUID().uuidString).mov")
    try Data([1, 2, 3]).write(to: source)
    return try await store.createRun(copying: source, durationSeconds: 30).id
}

private func sampleVehicle() -> VehicleInfo {
    VehicleInfo(
        vin: sampleVIN, modelYear: "2003", make: "HONDA", model: "Accord", trim: "EX", bodyClass: "Sedan/Saloon",
        engine: "2.4L I4", driveType: "FWD", plantCountry: "UNITED STATES (USA)", errorCodes: ["0"], errorText: "",
        suggestedVIN: "", trusted: true, decodedAt: t0)
}

private func sampleRecall() -> Recall {
    Recall(
        campaignNumber: "23V123000", component: "AIR BAGS", summary: "Inflator may rupture.", consequence: "Injury risk.",
        remedy: "Dealers will replace the inflator.", reportReceivedDateText: "05/03/2023",
        reportReceivedDate: Date(timeIntervalSince1970: 1_677_974_400), manufacturer: "Honda", notes: nil,
        parkIt: true, parkOutSide: false, overTheAirUpdate: false)
}

private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
    let data = try JSONEncoder().encode(value)
    return try JSONDecoder().decode(T.self, from: data)
}

/// Synchronous so `FileManager.DirectoryEnumerator` is not iterated from an async context.
private func filesContaining(_ needle: String, under folders: [URL]) -> (offenders: [String], jsonFilesChecked: Int) {
    var offenders: [String] = []
    var jsonChecked = 0
    for folder in folders {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
        for case let url as URL in files {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: url) else { continue }
            if String(decoding: data, as: UTF8.self).contains(needle) { offenders.append(url.lastPathComponent) }
            if url.pathExtension == "json" { jsonChecked += 1 }
        }
    }
    return (offenders, jsonChecked)
}

// MARK: - Tests

@Suite struct VehicleModelsTests {
    @Test func vehicleRecordRoundTrips() throws {
        let lookup = RecallLookup(
            status: .checked, queriedMake: "HONDA", queriedModel: "ACCORD", queriedYear: "2003",
            recalls: [sampleRecall()], fetchedAt: t0)
        let record = VehicleRecord(enteredVIN: sampleVIN, vehicle: sampleVehicle(), recalls: lookup, updatedAt: t0)
        #expect(record.schemaVersion == 1)
        #expect(try roundTrip(record) == record)
        #expect(sampleVehicle().source == "NHTSA vPIC")

        let bare = VehicleRecord(enteredVIN: "12345", vehicle: nil, recalls: nil, updatedAt: t0)
        #expect(try roundTrip(bare) == bare)
    }

    @Test func recallLookupStatusesRoundTrip() throws {
        let statuses: [RecallLookup.Status] = [
            .checked, .noMatch, .notChecked(reason: "offline"), .needsModelPick(candidates: ["F-150", "F150"]),
        ]
        for status in statuses {
            let lookup = RecallLookup(
                status: status, queriedMake: "FORD", queriedModel: "F-150", queriedYear: "2020", recalls: [], fetchedAt: t0)
            #expect(try roundTrip(lookup) == lookup)
        }
    }

    @Test func runFileVehiclePathIsVehicleJSON() {
        #expect(RunFile.vehicle.relativePath == "vehicle.json")
    }

    @Test func runFolderWithoutVehicleJSONReadsAsNil() async throws {
        let store = makeStore()
        let run = try await makeRun(in: store)
        #expect(try await store.read(.vehicle, run: run) == nil)
    }

    @Test func vehicleFileSurvivesRevisionReruns() async throws {
        let store = makeStore()
        let run = try await makeRun(in: store)
        let record = VehicleRecord(enteredVIN: sampleVIN, vehicle: sampleVehicle(), recalls: nil, updatedAt: t0)
        let data = try JSONEncoder().encode(record)
        try await store.write(data, .vehicle, run: run)

        let first = try await store.beginRevision(for: run, config: GeminiRunConfig())
        try await store.removeDerivedFiles(revision: first, run: run)
        let second = try await store.beginRevision(for: run, config: GeminiRunConfig())
        try await store.removeDerivedFiles(revision: second, run: run)

        let read = try #require(try await store.read(.vehicle, run: run))
        #expect(read == data)
        #expect(try JSONDecoder().decode(VehicleRecord.self, from: read) == record)
        #expect(try await store.state(for: run).revision == second)
    }

    @Test func vinNeverAppearsInAGeminiRequest() async throws {
        let store = makeStore()
        let run = try await makeRun(in: store)

        // The VIN is stored both ways it can live in a run: vehicle.json and scope.vehicleId.
        let record = VehicleRecord(enteredVIN: sampleVIN, vehicle: sampleVehicle(), recalls: nil, updatedAt: t0)
        try await store.write(try JSONEncoder().encode(record), .vehicle, run: run)
        try await store.update(run) { $0.scope = InspectionScope(vehicleId: sampleVIN) }
        // Non-vacuous: the VIN really is on disk where the test expects it.
        let vehicleData = try #require(try await store.read(.vehicle, run: run))
        #expect(String(decoding: vehicleData, as: UTF8.self).contains(sampleVIN))

        let client = RecordingClient()
        let service = GeminiVideoService(client: client, store: store, now: { t0 }, sleep: { _ in })
        let pipeline = ReportPipeline(
            store: store, service: service, compressor: NoopCompressor(),
            frameFactory: FakeFrameFactory(), annotator: PassThroughAnnotator(), now: { t0 })

        await pipeline.start(run: run, config: GeminiRunConfig())
        await pipeline.rerunPass1(run: run, config: GeminiRunConfig())
        #expect(try await store.state(for: run).stage == .rendered)

        // Pass 1 and Pass 2 both ran, twice.
        let bodies = await client.recorder.bodies
        #expect(bodies.contains { String(decoding: $0, as: UTF8.self).contains("inlineData") })
        #expect(bodies.count >= 4)
        for body in bodies {
            #expect(!String(decoding: body, as: UTF8.self).contains(sampleVIN))
        }

        // Nothing written under any r<N>/ folder (config, pass1, pass1.call, pass2/*, report, ...) carries it either.
        let runFolder = store.url(for: .vehicle, run: run).deletingLastPathComponent()
        let revisionFolders = try FileManager.default.contentsOfDirectory(at: runFolder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("r") && $0.hasDirectoryPath }
        #expect(revisionFolders.count == 2)
        let scan = filesContaining(sampleVIN, under: revisionFolders)
        #expect(scan.offenders.isEmpty, "VIN found in \(scan.offenders)")
        let textFilesChecked = scan.jsonFilesChecked
        #expect(textFilesChecked >= 8)
    }
}
