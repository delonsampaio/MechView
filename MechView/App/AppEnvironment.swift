import AVFoundation
import Foundation
import MechViewKit
import UIKit

// MARK: - Seams the view models depend on

/// What the view models need from the pipeline. `ReportPipeline` conforms below; tests inject a fake.
protocol PipelineControlling: Sendable {
    func start(run: UUID, config: GeminiRunConfig) async
    func rerunPass1(run: UUID, config: GeminiRunConfig) async
    /// A new stream per call. It does not replay the current state.
    func updates() async -> AsyncStream<RunState>
    func report(for run: UUID) async throws -> InspectionReport
}

extension ReportPipeline: PipelineControlling {}

/// Which `GeminiRunConfig` a new or retried run uses. The Prompt Playground replaces the default.
/// Main-actor, like every caller (the view models): the config is read on the main actor and only
/// the `Sendable` value is handed to the pipeline.
@MainActor
protocol RunConfigProviding {
    func runConfig() -> GeminiRunConfig
}

struct DefaultRunConfigProvider: RunConfigProviding {
    func runConfig() -> GeminiRunConfig { GeminiRunConfig() }
}

/// Wraps `UIApplication.isIdleTimerDisabled` so a test can observe it.
@MainActor
protocol IdleTimerControlling {
    func setDisabled(_ disabled: Bool)
}

struct SystemIdleTimer: IdleTimerControlling {
    func setDisabled(_ disabled: Bool) {
        UIApplication.shared.isIdleTimerDisabled = disabled
    }
}

/// Masks the loaded API key (whatever it looks like) and anything shaped like a key in text that is
/// shown on screen or logged. Holds the key only to find it in text; never prints or stores it.
struct TextRedactor: Sendable {
    private let secrets: [String]

    init(secrets: [String] = []) {
        self.secrets = secrets
    }

    func callAsFunction(_ text: String) -> String {
        Redactor.redact(text: text, secrets: secrets)
    }
}

// MARK: - Wiring

/// Builds the store, the Gemini client and the pipeline once. A missing or placeholder API key
/// does not stop the app from starting: `keyProblem` carries the message the Home screen shows.
@MainActor
final class AppEnvironment {
    /// Runs that just finished, so their report searches its video for a VIN once.
    let freshRuns = FreshRuns()
    let store: any InspectionStore
    let pipeline: any PipelineControlling
    let configProvider: any RunConfigProviding
    /// Where the Prompt Playground keeps its settings. On a real launch it is also `configProvider`.
    let playgroundConfig: PlaygroundConfigStore
    /// For the Playground's "List models". `nil` in fixture mode.
    let client: (any GeminiClient)?
    /// `nil` when a usable key was found. Never contains the key.
    let keyProblem: String?
    /// Run it over any pipeline or network error text before showing it.
    let redactor: TextRedactor
    /// VIN decode and recalls (NHTSA). Never sees the Gemini key or transport.
    let vehicleProvider: any VehicleDataProvider
    /// On-device VIN reading for the vehicle sheet's Scan VIN. Nothing it sees leaves the device.
    let vinReader: any VINReading
    let videoVINFinder: any VideoVINFinding
    let cameraAccess: any CameraAccessChecking
    /// The walkaround being recorded, kept until its run exists.
    let pendingRecording: PendingRecordingStore
    /// Makes the bay camera. `nil` where the device has none.
    let makeRecorder: (@MainActor () -> any BayRecorder)?

    /// The report's full-screen photos. The full-size frame comes from the run's original video.
    func makePhotoViewerModel(runID: UUID, sections: [ReportSection], startID: String) -> PhotoViewerModel {
        let store = self.store
        return PhotoViewerModel(
            sections: sections, startID: startID,
            originalURL: {
                guard let state = try? await store.state(for: runID) else { return nil }
                return store.url(for: .original(state.originalFileName), run: runID)
            },
            frames: SharpFrameReader(), annotator: AnnotatedImageRenderer())
    }

    /// `originalVideoURL` must be the run's `RunFile.original`, never `compressed.mp4`.
    func makeScanModel(originalVideoURL: URL?, durationSeconds: Double?) -> VINScanViewModel {
        VINScanViewModel(
            reader: vinReader, videoFinder: videoVINFinder, camera: cameraAccess,
            originalVideoURL: originalVideoURL, videoDurationSeconds: durationSeconds)
    }

    /// NHTSA's own session: ephemeral (no on-disk cache of URLs that contain the VIN) and short
    /// timeouts. The Gemini transport's long timeouts are never reused for these small lookups.
    static func vehicleSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        return configuration
    }

    static func makeVehicleProvider() -> NHTSAVehicleProvider {
        NHTSAVehicleProvider(
            transport: URLSessionTransport(session: URLSession(configuration: vehicleSessionConfiguration())))
    }

    /// `rootDirectory` and `infoDictionary` default to the app's real values; tests pass their own.
    init(
        rootDirectory: URL? = nil,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        playgroundConfig: PlaygroundConfigStore = PlaygroundConfigStore(),
        configProvider: (any RunConfigProviding)? = nil
    ) {
        let root = rootDirectory ?? URL.documentsDirectory.appendingPathComponent("Inspections", isDirectory: true)
        let store = FileInspectionStore(root: root)

        let apiKey: String
        var problem: String?
        do {
            apiKey = try SecretsLoader.apiKey(from: infoDictionary ?? [:])
        } catch {
            apiKey = ""
            problem = (error as? GeminiError)?.errorDescription ?? "The Gemini API key could not be read."
        }

        // With an empty key the authorizer refuses every request, so nothing is ever sent unauthorized.
        let client = GeminiRESTClient(authorizer: APIKeyAuthorizer(apiKey: apiKey), transport: URLSessionTransport())
        let service = GeminiVideoService(client: client, store: store, now: { Date() })

        self.store = store
        self.configProvider = configProvider ?? playgroundConfig
        self.playgroundConfig = playgroundConfig
        self.client = client
        self.keyProblem = problem
        self.redactor = TextRedactor(secrets: [apiKey])
        self.vehicleProvider = Self.makeVehicleProvider()
        let reader = VisionVINReader()
        self.vinReader = reader
        self.videoVINFinder = VideoVINFinder(reader: reader)
        self.cameraAccess = SystemCameraAccess()
        self.pendingRecording = PendingRecordingStore(
            directory: URL.applicationSupportDirectory.appendingPathComponent("PendingRecording", isDirectory: true))
        var makeRecorder: (@MainActor () -> any BayRecorder)?
        if AVCaptureDevice.default(for: .video) != nil {
            makeRecorder = { CaptureBayRecorder() }
        }
        self.makeRecorder = makeRecorder
        self.pipeline = ReportPipeline(
            store: store,
            service: service,
            compressor: VideoCompressor(),
            frameFactory: FrameExtractorFactory(),
            annotator: AnnotatedImageRenderer())
    }

    /// The environment the app starts with. A Debug build launched with `-UITestFixture <name>` gets
    /// canned data and a fake pipeline (see `UITestFixtures.swift`); everything else gets the real one.
    static func forLaunch() -> AppEnvironment {
        #if DEBUG
        if let fixture = UITestFixture.current() { return AppEnvironment(fixture: fixture) }
        #endif
        return AppEnvironment()
    }

    #if DEBUG
    /// Wires pre-built parts together (UI-test fixtures).
    init(
        store: any InspectionStore,
        pipeline: any PipelineControlling,
        configProvider: any RunConfigProviding,
        playgroundConfig: PlaygroundConfigStore,
        keyProblem: String?,
        vehicleProvider: any VehicleDataProvider = FixtureVehicleProvider(),
        vinReader: any VINReading = VisionVINReader(),
        videoVINFinder: (any VideoVINFinding)? = nil,
        cameraAccess: any CameraAccessChecking = SystemCameraAccess(),
        pendingRecording: PendingRecordingStore = PendingRecordingStore(
            directory: URL.temporaryDirectory.appendingPathComponent("MechViewFixtureRecording")),
        makeRecorder: (@MainActor () -> any BayRecorder)? = nil
    ) {
        self.store = store
        self.pipeline = pipeline
        self.configProvider = configProvider
        self.playgroundConfig = playgroundConfig
        self.client = nil
        self.keyProblem = keyProblem
        self.redactor = TextRedactor()
        self.vehicleProvider = vehicleProvider
        self.vinReader = vinReader
        self.videoVINFinder = videoVINFinder ?? VideoVINFinder(reader: vinReader)
        self.cameraAccess = cameraAccess
        self.pendingRecording = pendingRecording
        self.makeRecorder = makeRecorder
    }
    #endif
}

#if DEBUG
/// The fixture environment's vehicle provider: never touches the network. Decoding answers "offline"
/// and recalls are "not checked" until a fixture supplies canned vehicle data.
struct FixtureVehicleProvider: VehicleDataProvider {
    func decode(_ vin: VIN, modelYear: String?) async throws -> VehicleInfo {
        throw VehicleLookupError.offline
    }

    func recalls(for vehicle: VehicleInfo, modelOverride: String?) async throws -> RecallLookup {
        RecallLookup(
            status: .notChecked(reason: "offline"), queriedMake: vehicle.make,
            queriedModel: modelOverride ?? vehicle.model, queriedYear: vehicle.modelYear, recalls: [],
            fetchedAt: Date())
    }

    func recallsUnderDecodedName(for vehicle: VehicleInfo) async throws -> RecallLookup {
        try await recalls(for: vehicle, modelOverride: nil)
    }
}
#endif
