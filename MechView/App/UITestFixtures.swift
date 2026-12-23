#if DEBUG
import CoreGraphics
import Foundation
import ImageIO
import MechViewKit
import UIKit

// UI-test fixtures. Compiled into Debug builds only; a Release build contains none of this.
//
// Launching with `-UITestFixture <name>` swaps the app's store and pipeline for canned ones:
// the store lives in a temp folder filled with finished run folders, and the pipeline is a
// fake that never touches the network, the key, the photo library or the video compressor.

/// The canned scenarios a UI test can ask for.
enum UITestFixture: String, Sendable {
    /// One finished run: a red finding with an arrow, a yellow one with no measured value and a very
    /// long summary, a green one without an arrow.
    case reportMixed = "report-mixed"
    /// One finished run with no findings.
    case reportEmpty = "report-empty"
    /// One failed run (rate limited during upload), no report.
    case runFailed = "run-failed"
    /// One run that failed while drawing arrows, with a report that is missing some arrows.
    case runPartial = "run-partial"
    /// One finished run whose report file is missing, so the report screen shows its error.
    case reportBroken = "report-broken"
    /// No runs and no usable API key: Home shows the key banner and import is disabled.
    case keyMissing = "key-missing"
    /// The mixed report, plus a vehicle provider that decodes any valid VIN to a BMW X3 with two recalls.
    case vehicleReady = "vehicle-ready"
    /// The mixed report with a stub original video, a fake VIN reader and video finder (two canned candidates:
    /// a barcode read and a read that needs checking) and no camera, like the simulator.
    case vinScanReady = "vin-scan-ready"
    /// Like `vinScanReady`, but the scan finds nothing.
    case vinScanEmpty = "vin-scan-empty"

    /// A run that failed once, with its report and a stub original video ready. Try again finishes it on the
    /// Processing screen, which then opens the report, like a real run.
    case runFinishes = "run-finishes"
    /// Like `runFinishes`, but the video holds one clean VIN, so the report loads and looks it up by itself.
    case runFinishesClean = "run-finishes-clean"
    /// Like `runFinishes`, but the video holds only a VIN that needs checking.
    case runFinishesCheck = "run-finishes-check"

    /// The mixed report with a pretend bay camera.
    case cameraReady = "camera-ready"
    /// Like `cameraReady`, with a recording left over from earlier.
    case cameraLeftover = "camera-leftover"

    static let launchArgument = "-UITestFixture"

    /// The fixture named after `-UITestFixture` in `arguments`, if any.
    static func current(arguments: [String] = ProcessInfo.processInfo.arguments) -> UITestFixture? {
        guard let index = arguments.firstIndex(of: launchArgument), arguments.indices.contains(index + 1) else {
            return nil
        }
        return UITestFixture(rawValue: arguments[index + 1])
    }
}

extension AppEnvironment {
    /// Fixture environment: a fresh temp store and the fake pipeline. No key is read, so `keyProblem` is nil.
    convenience init(fixture: UITestFixture) {
        let root = URL.temporaryDirectory.appendingPathComponent("MechViewUITestFixture", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        let store = FileInspectionStore(root: root)
        // A throwaway suite, so a UI test never reads or writes the real saved settings.
        let playgroundConfig = PlaygroundConfigStore(
            defaults: UserDefaults(suiteName: "mechview.uitest.playground") ?? .standard)
        playgroundConfig.reset()
        let pending = PendingRecordingStore(directory: root.appendingPathComponent("PendingRecording"))
        if fixture == .cameraLeftover, let url = try? pending.newSegmentURL(now: Date()) {
            try? Data(repeating: 1, count: 16).write(to: url)
        }
        var makeRecorder: (@MainActor () -> any BayRecorder)?
        if fixture == .cameraReady || fixture == .cameraLeftover {
            makeRecorder = { FixtureBayRecorder() }
        }
        self.init(
            store: store,
            pipeline: FixturePipeline(store: store, fixture: fixture),
            configProvider: DefaultRunConfigProvider(),
            playgroundConfig: playgroundConfig,
            keyProblem: fixture == .keyMissing
                ? "No Gemini API key was found. Add it to Secrets.xcconfig and rebuild." : nil,
            vehicleProvider: fixture.usesReadyVehicleProvider ? ReadyVehicleProvider() : FixtureVehicleProvider(),
            vinReader: FixtureVINReader(findsVIN: fixture != .vinScanEmpty),
            videoVINFinder: FixtureVideoVINFinder(candidates: fixture.videoCandidates),
            cameraAccess: FixtureCameraAccess(),
            pendingRecording: pending,
            makeRecorder: makeRecorder)
    }
}

private extension UITestFixture {
    var usesReadyVehicleProvider: Bool {
        switch self {
        case .vehicleReady, .vinScanReady, .vinScanEmpty: true
        case _ where isFinishingRun: true
        default: false
        }
    }

    /// The run folder gets a stub original video, so "Find VIN in video" is offered.
    var hasOriginalVideo: Bool { self == .vinScanReady || self == .vinScanEmpty || isFinishingRun }

    /// A run that finishes when Try again is tapped (see `runFinishes`).
    var isFinishingRun: Bool { self == .runFinishes || self == .runFinishesClean || self == .runFinishesCheck }

    /// What the fake video finder answers.
    var videoCandidates: [VINCandidate] {
        switch self {
        case .vinScanEmpty: []
        case .runFinishesClean: [FixtureVINScan.candidates[0]]
        case .runFinishesCheck: [FixtureVINScan.candidates[1]]
        default: FixtureVINScan.candidates
        }
    }
}

// MARK: - Fake VIN scan

/// What the fake reader and finder return. Never read from an image or a video.
enum FixtureVINScan {
    /// A valid VIN read from a barcode (the first row; nothing to check).
    static let barcodeVIN = "1HGCM82633A004352"
    /// A VIN that needed one S/5-style swap (the second row; shows "Verify characters").
    static let swappedVIN = "1M8GDM9AXKP042788"

    static var candidates: [VINCandidate] {
        [
            VINCandidate(vin: barcodeVIN, tier: .barcodeValid, source: .video(seconds: 4), confidence: nil),
            VINCandidate(vin: swappedVIN, tier: .textValidAfterOneSwap, source: .video(seconds: 11), confidence: 0.8),
        ]
    }
}

/// A photo always "contains" the barcode VIN (or nothing, in the empty fixture).
struct FixtureVINReader: VINReading {
    let findsVIN: Bool

    func readItems(in image: CGImage, orientation: CGImagePropertyOrientation) async throws -> [RecognizedItem] {
        guard findsVIN else { return [] }
        return [RecognizedItem(kind: .barcode, text: FixtureVINScan.barcodeVIN, confidence: nil, lineIndex: nil)]
    }
}

/// Reports a little progress, then answers with the canned candidates.
struct FixtureVideoVINFinder: VideoVINFinding {
    let candidates: [VINCandidate]

    func find(
        in url: URL, durationSeconds: Double, progress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> [VINCandidate] {
        for done in 1...3 {
            try await Task.sleep(for: .milliseconds(150))
            progress(done, 3)
        }
        return candidates
    }
}

/// No camera, like the simulator.
struct FixtureCameraAccess: CameraAccessChecking {
    func current() -> CameraAccess { .notAvailable }
    func requestAccess() async -> Bool { false }
}

// MARK: - Fake vehicle provider

/// Answers like a healthy NHTSA: any VIN decodes to a trusted BMW X3, with two recalls, one of them "park it" and "park outside".
/// Never touches the network.
struct ReadyVehicleProvider: VehicleDataProvider {
    func decode(_ vin: VIN, modelYear: String?) async throws -> VehicleInfo {
        VehicleInfo(
            vin: vin.value, modelYear: "2011", make: "BMW", model: "X3", trim: "xDrive35i",
            bodyClass: "Sport Utility Vehicle (SUV)/Multi-Purpose Vehicle (MPV)",
            engine: "3.0L L6 DOHC 24V", driveType: "AWD/All-Wheel Drive", plantCountry: "UNITED STATES (USA)",
            errorCodes: ["0"], errorText: "0 - VIN decoded clean. Check Digit (9th position) is correct",
            suggestedVIN: "", trusted: true, decodedAt: Date())
    }

    func recalls(for vehicle: VehicleInfo, modelOverride: String?) async throws -> RecallLookup {
        RecallLookup(
            status: .checked, queriedMake: vehicle.make, queriedModel: modelOverride ?? vehicle.model,
            queriedYear: vehicle.modelYear,
            recalls: [
                Recall(
                    campaignNumber: "00V000001", component: "FUEL SYSTEM, GASOLINE:DELIVERY:FUEL PUMP",
                    summary: "The fuel pump may fail, causing the engine to stall while driving.",
                    consequence: "An engine stall increases the risk of a crash.",
                    remedy: "Dealers will replace the fuel pump free of charge.",
                    reportReceivedDateText: "01/03/2020", reportReceivedDate: Self.utcDate(2020, 3, 1), manufacturer: "BMW of North America, LLC",
                    notes: nil, parkIt: true, parkOutSide: true, overTheAirUpdate: false),
                Recall(
                    campaignNumber: "00V000002", component: "BACK OVER PREVENTION:REAR VISIBILITY",
                    summary: "The rear camera image may not display.",
                    consequence: "A missing camera image can reduce rear visibility.",
                    remedy: "Dealers will update the software free of charge.",
                    reportReceivedDateText: "15/06/2021", reportReceivedDate: Self.utcDate(2021, 6, 15), manufacturer: "BMW of North America, LLC",
                    notes: nil, parkIt: false, parkOutSide: false, overTheAirUpdate: true),
            ],
            fetchedAt: Date())
    }

    /// UTC midnight, like the dates the real provider parses.
    private static func utcDate(_ year: Int, _ month: Int, _ day: Int) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    func recallsUnderDecodedName(for vehicle: VehicleInfo) async throws -> RecallLookup {
        try await recalls(for: vehicle, modelOverride: nil)
    }
}

// MARK: - Fake pipeline

/// Serves a fixture's runs from the store and its reports from memory. `start` never does real
/// work: it records the call and moves the run to the stage a retry would reach first.
actor FixturePipeline: PipelineControlling {
    private let store: any InspectionStore
    private let fixture: UITestFixture
    private var seeding: Task<[UUID: InspectionReport], Never>?
    private var continuations: [UUID: AsyncStream<RunState>.Continuation] = [:]
    /// Runs `start` was called for, in order.
    private(set) var startedRuns: [UUID] = []
    private(set) var rerunRuns: [UUID] = []

    init(store: any InspectionStore, fixture: UITestFixture) {
        self.store = store
        self.fixture = fixture
    }

    func start(run: UUID, config: GeminiRunConfig) async {
        startedRuns.append(run)
        let stage = fixture.retryStage
        guard let state = try? await store.update(run, { state in
            state.stage = stage
            if fixture.isFinishingRun { state.revision = 1 }
            state.failedStage = nil
            state.failureMessage = nil
        }) else { return }
        publish(state)
    }

    func rerunPass1(run: UUID, config: GeminiRunConfig) async {
        rerunRuns.append(run)
    }

    func updates() async -> AsyncStream<RunState> {
        // The store is filled before the first screen reads it: every screen subscribes first.
        _ = await reports()
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: RunState.self, bufferingPolicy: .unbounded)
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    func report(for run: UUID) async throws -> InspectionReport {
        guard let report = await reports()[run] else { throw ReportPipelineError.reportNotFound(run) }
        return report
    }

    // MARK: Private

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    private func publish(_ state: RunState) {
        for continuation in continuations.values { continuation.yield(state) }
    }

    /// Builds the fixture once and returns its reports by run id.
    private func reports() async -> [UUID: InspectionReport] {
        if let seeding { return await seeding.value }
        let store = store
        let fixture = fixture
        let task = Task { await FixtureBuilder.build(fixture, into: store) }
        seeding = task
        return await task.value
    }
}

private extension UITestFixture {
    /// Where `FixturePipeline.start` leaves the run, so a tap on Retry visibly does something.
    var retryStage: RunStage {
        switch self {
        case .runPartial: .pass2Done
        case .runFinishes, .runFinishesClean, .runFinishesCheck: .rendered
        default: .uploaded
        }
    }
}

// MARK: - Fixture data

/// Writes a fixture's run folders (state, report, raw frames and annotated frames) through the store.
enum FixtureBuilder {
    private static let runID = UUID(uuidString: "00000000-0000-4000-8000-0000000000A1")!

    /// Returns the reports the fake pipeline serves, by run id.
    static func build(_ fixture: UITestFixture, into store: any InspectionStore) async -> [UUID: InspectionReport] {
        let created = Date(timeIntervalSinceNow: -3600)
        let base = RunState(
            id: runID, createdAt: created, originalFileName: "original.mov",
            durationSeconds: 95, stage: .rendered, revision: 1)
        do {
            switch fixture {
            case .reportMixed, .vehicleReady, .vinScanReady, .vinScanEmpty, .cameraReady, .cameraLeftover:
                let report = try await seed(
                    store, state: base, findings: mixedFindings, boxes: mixedBoxes, created: created)
                if fixture.hasOriginalVideo {
                    // A stand-in: only its existence matters, the fake finder never decodes it.
                    try await store.write(Data(repeating: 0, count: 64), .original(base.originalFileName), run: runID)
                }
                return [runID: report]

            case .reportEmpty:
                let report = try await seed(store, state: base, findings: [], boxes: [:], created: created)
                return [runID: report]

            case .runFailed:
                var state = base
                state.stage = .failed
                state.revision = 0
                state.failedStage = .uploading
                state.failureMessage = "The report service is busy right now. Wait a minute and try again."
                try await store.save(state)
                return [:]

            case .reportBroken:
                var state = base
                state.findingCount = 2
                state.worstSeverity = .red
                try await store.save(state)
                return [:]

            case .runFinishes, .runFinishesClean, .runFinishesCheck:
                let report = try await seed(
                    store, state: base, findings: mixedFindings, boxes: mixedBoxes, created: created)
                try await store.write(Data(repeating: 0, count: 64), .original(base.originalFileName), run: runID)
                _ = try await store.update(runID) { state in
                    state.stage = .failed
                    state.revision = 0
                    state.failedStage = .uploading
                    state.failureMessage = "The report service is busy right now. Wait a minute and try again."
                }
                return [runID: report]

            case .keyMissing:
                return [:]

            case .runPartial:
                var state = base
                state.stage = .failed
                state.failedStage = .pass2Done
                state.failureMessage = "1 of 2 findings could not be located in their frames (fixture). The report is ready without those arrows; retry to try again."
                let report = try await seed(
                    store, state: state, findings: Array(mixedFindings.prefix(2)), boxes: mixedBoxes, created: created)
                return [runID: report]
            }
        } catch {
            return [:]
        }
    }

    /// Writes the report, the frames and the annotated images for `findings`, then the run state with
    /// the summary fields the Home list shows.
    private static func seed(
        _ store: any InspectionStore,
        state: RunState,
        findings: [Finding],
        boxes: [String: NormalizedBox],
        created: Date
    ) async throws -> InspectionReport {
        let report = InspectionReport.make(
            runID: state.id, createdAt: created, modelID: "fixture",
            findings: findings,
            outcomes: findings.map {
                Pass2Outcome(findingID: $0.id, box: boxes[$0.id], usedTimestamp: $0.timestampSeconds)
            })
        let renderer = AnnotatedImageRenderer()
        for (index, entry) in report.findings.enumerated() {
            let finding = entry.finding
            let frame = try makeFrame(for: finding, variant: index)
            let annotated = try await renderer.annotate(
                frameJPEG: frame, box: boxes[finding.id], severity: finding.severity)
            try await store.write(frame, .frame(state.revision, finding.id), run: state.id)
            try await store.write(annotated, .annotated(state.revision, finding.id), run: state.id)
        }
        try await store.write(JSONEncoder().encode(report), .report(state.revision), run: state.id)
        // What the Prompt Playground shows for this run: the Pass 1 result and its masked request.
        try await store.write(pass1JSON(findings), .pass1(state.revision), run: state.id)
        try await store.write(callLogJSON, .pass1Call(state.revision), run: state.id)
        var saved = state
        saved.findingCount = report.findings.count
        saved.worstSeverity = report.findings.first?.finding.severity
        try await store.save(saved)
        return report
    }

    // MARK: Pass 1 files

    private static func pass1JSON(_ findings: [Finding]) throws -> Data {
        struct File: Encodable {
            var rawResponse: String
            var findings: [Finding]
            var dropped: [DroppedFinding]
        }
        return try JSONEncoder().encode(File(rawResponse: #"{"findings":[]}"#, findings: findings, dropped: []))
    }

    private static var callLogJSON: Data {
        get throws {
            let body = #"{"contents":[{"parts":[{"fileData":{"fileUri":"https://example.test/files/abc"}}]}]}"#
            let log = CallLog(
                method: "POST", path: "/v1beta/models/gemini-4-hydrogen:generateContent",
                redactedHeaders: ["x-goog-api-key": "***", "content-type": "application/json"],
                requestBody: Data(body.utf8), statusCode: 200, durationSeconds: 14.2)
            return try JSONEncoder().encode(log)
        }
    }

    // MARK: Findings

    private static var mixedFindings: [Finding] {
        [
            Finding(
                id: "f1", component: "Front brake pads", severity: .red, category: .safety,
                timestampSeconds: 12.0, measuredValue: "2 mm",
                techTranscript: "Front pads are down to about two millimetres, metal is starting to show.",
                customerSummary: "Your front brake pads are almost worn out. They should be replaced soon to keep stopping distances safe.",
                visualTargetHint: "the front brake pad"),
            Finding(
                id: "f2", component: "Rear tires", severity: .yellow, category: .maintenance,
                timestampSeconds: 41.5, measuredValue: nil,
                techTranscript: "Rears are wearing on the inside edge, getting low but not bad yet.",
                customerSummary: longSummary,
                visualTargetHint: "the inner edge of the rear tire"),
            Finding(
                id: "f3", component: "Battery", severity: .green, category: .reliability,
                timestampSeconds: 78.0, measuredValue: "12.6 V",
                techTranscript: "Battery tests fine, twelve point six volts at rest.",
                customerSummary: "Your battery is in good shape.",
                visualTargetHint: "the battery"),
        ]
    }

    /// The red finding has a box (so an arrow is drawn); the green one has none.
    private static var mixedBoxes: [String: NormalizedBox] {
        var boxes: [String: NormalizedBox] = [:]
        if let box = NormalizedBox(array: [520, 330, 640, 700]) { boxes["f1"] = box }
        if let box = NormalizedBox(array: [300, 200, 420, 600]) { boxes["f2"] = box }
        return boxes
    }

    private static let longSummary = """
        Both rear tires are wearing faster on the inside edge than on the rest of the tread. \
        They are still legal and safe to drive on today, but the uneven wear usually points to a wheel \
        alignment that has drifted out of specification, and left alone it will shorten the life of both \
        tires and may make the car pull slightly when you brake. We suggest having the alignment checked \
        at your next service visit and rotating the tires at the same time so the wear evens out. If you \
        notice the steering wheel sitting off-centre, a vibration at highway speed, or the car drifting to \
        one side on a flat road, book the check sooner. No work is needed today, and nothing about this \
        finding affects whether the car is safe to drive home. We will measure the tread depth again at \
        the next visit and compare it with today's reading so you can see how quickly the tires are wearing.
        """

    // MARK: Frames

    /// A 1080 x 1920 portrait JPEG: a grey road-ish scene with a coloured block where the box sits.
    private static func makeFrame(for finding: Finding, variant: Int) throws -> Data {
        let size = CGSize(width: 1080, height: 1920)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let tints: [UIColor] = [
            UIColor(white: 0.30, alpha: 1), UIColor(red: 0.28, green: 0.32, blue: 0.38, alpha: 1),
            UIColor(red: 0.30, green: 0.36, blue: 0.30, alpha: 1),
        ]
        let data = renderer.jpegData(withCompressionQuality: 0.9) { context in
            tints[variant % tints.count].setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(white: 0.20, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: size.height * 0.62, width: size.width, height: size.height * 0.38))
            // The "component": a lighter block in the middle of where the box is drawn.
            UIColor(red: 0.75, green: 0.72, blue: 0.62, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 380, y: 1060, width: 300, height: 180))
            let label = finding.component as NSString
            label.draw(
                at: CGPoint(x: 60, y: 90),
                withAttributes: [
                    .font: UIFont.boldSystemFont(ofSize: 64),
                    .foregroundColor: UIColor.white,
                ])
        }
        guard !data.isEmpty else { throw AnnotationError.encodingFailed }
        return data
    }
}
#endif
