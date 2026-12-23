import CoreGraphics
import Foundation
import ImageIO
import MechViewKit
import Testing
import UIKit
@testable import MechView

// MARK: - Fakes

/// A gate a fake parks at until `open()`. It ignores cancellation on purpose, so a test can deliver a
/// LATE result after `cancel()`. Bounded: a gate never opened records an issue after ten seconds and lets
/// the caller go, so a regression fails instead of hanging the run.
private actor ScanGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var arrivals = 0

    func wait() async {
        arrivals += 1
        guard !isOpen else { return }
        let index = arrivals
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            await self?.expire(index)
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let parked = waiters
        waiters = []
        parked.forEach { $0.resume() }
    }

    private func expire(_ index: Int) {
        guard !waiters.isEmpty, !isOpen else { return }
        Issue.record("A scan gate was never opened")
        open()
    }

    /// Bounded (about two seconds).
    func waitForArrivals(_ count: Int) async {
        for _ in 0..<400 where arrivals < count { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

/// An error whose description carries recognized text: the view model must never show it.
private struct LeakyError: LocalizedError {
    let text: String
    var errorDescription: String? { "Failed while reading \(text)" }
}

private final class ScanReader: VINReading, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var seen: [CGImagePropertyOrientation] = []
    let items: [RecognizedItem]
    let error: (any Error)?
    let gate: ScanGate?

    init(items: [RecognizedItem] = [], error: (any Error)? = nil, gate: ScanGate? = nil) {
        self.items = items
        self.error = error
        self.gate = gate
    }

    var callCount: Int { lock.withLock { count } }
    var orientations: [CGImagePropertyOrientation] { lock.withLock { seen } }

    func readItems(in image: CGImage, orientation: CGImagePropertyOrientation) async throws -> [RecognizedItem] {
        lock.withLock {
            count += 1
            seen.append(orientation)
        }
        await gate?.wait()
        if let error { throw error }
        return items
    }
}

private final class ScanFinder: VideoVINFinding, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var progressHandler: (@Sendable (Int, Int) -> Void)?
    let result: [VINCandidate]
    let error: (any Error)?
    let reports: [(Int, Int)]
    let gate: ScanGate?

    init(result: [VINCandidate] = [], error: (any Error)? = nil, reports: [(Int, Int)] = [], gate: ScanGate? = nil) {
        self.result = result
        self.error = error
        self.reports = reports
        self.gate = gate
    }

    var callCount: Int { lock.withLock { calls } }
    var progress: (@Sendable (Int, Int) -> Void)? { lock.withLock { progressHandler } }

    func find(
        in url: URL, durationSeconds: Double, progress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> [VINCandidate] {
        lock.withLock {
            calls += 1
            progressHandler = progress
        }
        for (done, total) in reports { progress(done, total) }
        await gate?.wait()
        if let error { throw error }
        return result
    }
}

private final class FakeCamera: CameraAccessChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var state: CameraAccess
    private var asks = 0
    let grants: Bool
    /// The state after the prompt when it was granted (a profile could still block the camera).
    let stateAfterGrant: CameraAccess

    init(_ state: CameraAccess, grants: Bool = true, stateAfterGrant: CameraAccess = .available) {
        self.state = state
        self.grants = grants
        self.stateAfterGrant = stateAfterGrant
    }

    var requestCount: Int { lock.withLock { asks } }

    func current() -> CameraAccess { lock.withLock { state } }

    func requestAccess() async -> Bool {
        try? await Task.sleep(for: .milliseconds(20))
        return lock.withLock {
            asks += 1
            state = grants ? stateAfterGrant : .denied
            return grants
        }
    }
}

private actor ScanVehicleProvider: VehicleDataProvider {
    func decode(_ vin: VIN, modelYear: String?) async throws -> VehicleInfo {
        VehicleInfo(
            vin: vin.value, modelYear: "2003", make: "HONDA", model: "Accord", trim: "EX", bodyClass: "Coupe",
            engine: "", driveType: "", plantCountry: "", errorCodes: ["0"], errorText: "", suggestedVIN: "",
            trusted: true, decodedAt: Date(timeIntervalSince1970: 0))
    }

    func recalls(for vehicle: VehicleInfo, modelOverride: String?) async throws -> RecallLookup {
        RecallLookup(
            status: .checked, queriedMake: vehicle.make, queriedModel: vehicle.model, queriedYear: vehicle.modelYear,
            recalls: [], fetchedAt: Date(timeIntervalSince1970: 0))
    }

    func recallsUnderDecodedName(for vehicle: VehicleInfo) async throws -> RecallLookup {
        try await recalls(for: vehicle, modelOverride: nil)
    }
}

/// A store whose first `state(for:)` throws, like a read that fails once.
private final class FailFirstStateStore: InspectionStore, @unchecked Sendable {
    private let inner: FileInspectionStore
    private let lock = NSLock()
    private var reads = 0

    init(_ inner: FileInspectionStore) { self.inner = inner }

    var readCount: Int { lock.withLock { reads } }

    func state(for run: UUID) async throws -> RunState {
        let attempt = lock.withLock { () -> Int in
            reads += 1
            return reads
        }
        if attempt == 1 { throw InspectionStoreError.runNotFound(run) }
        return try await inner.state(for: run)
    }

    func createRun(copying source: URL, durationSeconds: Double) async throws -> RunState {
        try await inner.createRun(copying: source, durationSeconds: durationSeconds)
    }
    func save(_ state: RunState) async throws { try await inner.save(state) }
    func update(_ run: UUID, _ change: @Sendable (inout RunState) -> Void) async throws -> RunState {
        try await inner.update(run, change)
    }
    func write(_ data: Data, _ file: RunFile, run: UUID) async throws { try await inner.write(data, file, run: run) }
    func read(_ file: RunFile, run: UUID) async throws -> Data? { try await inner.read(file, run: run) }
    nonisolated func url(for file: RunFile, run: UUID) -> URL { inner.url(for: file, run: run) }
    func listRuns() async throws -> [RunState] { try await inner.listRuns() }
    func removeDerivedFiles(revision: Int, run: UUID) async throws {
        try await inner.removeDerivedFiles(revision: revision, run: run)
    }
    func beginRevision(for run: UUID, config: GeminiRunConfig) async throws -> Int {
        try await inner.beginRevision(for: run, config: config)
    }
}

// MARK: - Builders

private let honda = "1HGCM82633A004352"
/// A second valid VIN (check digit X).
private let otherVIN = "1M8GDM9AXKP042788"
/// A distinctive line of recognized text that must never reach an error, a log or a file.
private let noiseLine = "ZEBRAQUARTZ MFD 07/03 GVWR"

private func textItems(_ lines: String...) -> [RecognizedItem] {
    lines.enumerated().map { RecognizedItem(kind: .text, text: $1, confidence: 0.9, lineIndex: $0) }
}

private func photoData() -> Data { VINTestImages.jpeg(width: 64, height: 48) }

/// A unique folder for one test; removed by `cleanUp()`.
private struct ScratchFolder {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("vin-scan-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    func cleanUp() { try? FileManager.default.removeItem(at: url) }
}

/// Every file (recursively) under `folder`.
private func files(under folder: URL) -> Set<String> {
    guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
    return Set(enumerator.compactMap { ($0 as? URL)?.path })
}

@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
}

@MainActor
private func makeModel(
    reader: ScanReader = ScanReader(), finder: ScanFinder = ScanFinder(), camera: FakeCamera = FakeCamera(.available),
    video: URL? = nil, duration: Double? = nil
) -> VINScanViewModel {
    VINScanViewModel(reader: reader, videoFinder: finder, camera: camera, originalVideoURL: video, videoDurationSeconds: duration)
}

// MARK: - Tests

@MainActor @Suite(.timeLimit(.minutes(1)))
struct VINScanViewModelTests {
    // MARK: Photo

    @Test func aPhotoWithAVINGivesResults() async {
        let model = makeModel(reader: ScanReader(items: textItems("VIN \(honda)")))
        await model.scan(data: photoData())
        #expect(model.phase == .results)
        #expect(model.candidates.map(\.vin) == [honda])
        #expect(model.candidates.first?.source == .photo)
        #expect(!model.isBusy)
    }

    @Test func aPhotoWithoutAVINGivesNoResult() async {
        let model = makeModel(reader: ScanReader(items: textItems(noiseLine)))
        await model.scan(data: photoData())
        #expect(model.phase == .noResult)
        #expect(model.candidates.isEmpty)
        #expect(VINScanViewModel.noResultText
            == "Couldn't read a VIN. The door-jamb sticker works best: take a close photo, or type it.")
    }

    @Test func aReaderFailureIsPlainTextWithoutRecognizedStrings() async {
        let model = makeModel(reader: ScanReader(error: LeakyError(text: "\(honda) \(noiseLine)")))
        await model.scan(data: photoData())
        guard case .failed(let text) = model.phase else {
            Issue.record("Expected .failed, got \(model.phase)")
            return
        }
        #expect(!text.isEmpty)
        #expect(!text.contains(honda))
        #expect(!text.contains("ZEBRAQUARTZ"))
        #expect(!text.contains("Failed while reading"))
    }

    @Test func anUnreadablePhotoFailsWithoutCallingTheReader() async {
        let reader = ScanReader()
        let model = makeModel(reader: reader)
        await model.scan(data: Data("garbage".utf8))
        guard case .failed = model.phase else {
            Issue.record("Expected .failed, got \(model.phase)")
            return
        }
        #expect(reader.callCount == 0)
    }

    @Test func aDoubleScanRunsTheReaderOnce() async {
        let gate = ScanGate()
        let reader = ScanReader(items: textItems(honda), gate: gate)
        let model = makeModel(reader: reader)
        let data = photoData()
        let first = Task { await model.scan(data: data) }
        let second = Task { await model.scan(data: data) }
        await second.value
        #expect(model.phase == .reading)
        #expect(model.isBusy)
        await gate.open()
        await first.value
        #expect(reader.callCount == 1)
        #expect(model.phase == .results)
    }

    @Test func thePhaseIsBusyBeforeTheFirstAwait() async {
        let gate = ScanGate()
        let model = makeModel(reader: ScanReader(gate: gate))
        let task = Task { await model.scan(data: photoData()) }
        // The task has not run yet; once it starts, the phase must already read busy at its first suspension.
        await Task.yield()
        #expect(model.phase == .reading)
        await gate.open()
        await task.value
    }

    @Test func cancelWhileReadingReturnsIdleAndALateResultChangesNothing() async {
        let gate = ScanGate()
        let reader = ScanReader(items: textItems(honda), gate: gate)
        let model = makeModel(reader: reader)
        let task = Task { await model.scan(data: photoData()) }
        await gate.waitForArrivals(1)
        #expect(model.phase == .reading)
        model.cancel()
        #expect(model.phase == .idle)
        // The reader ignores cancellation and answers late.
        await gate.open()
        await task.value
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.phase == .idle)
        #expect(model.candidates.isEmpty)
    }

    @Test func aCameraImageIsReadWithItsOrientation() async {
        let reader = ScanReader(items: textItems(honda))
        let model = makeModel(reader: reader)
        let photo = UIImage(cgImage: VINTestImages.cgImage(width: 80, height: 40), scale: 1, orientation: .right)
        await model.scan(camera: photo)
        #expect(model.phase == .results)
        #expect(reader.orientations == [.right])
    }

    // MARK: Photo picker loading

    @Test func pickerLoadingShowsReadingAndIsCancellable() async {
        let gate = ScanGate()
        let reader = ScanReader(items: textItems(honda))
        let model = makeModel(reader: reader)
        let data = photoData()
        let task = Task { await model.scan(loading: { await gate.wait(); return data }) }
        await gate.waitForArrivals(1)
        #expect(model.phase == .reading)
        model.cancel()
        #expect(model.phase == .idle)
        await gate.open()
        await task.value
        #expect(model.phase == .idle)
        #expect(reader.callCount == 0)
    }

    @Test func pickerLoadingThatYieldsNothingFails() async {
        let model = makeModel()
        await model.scan(loading: { nil })
        guard case .failed = model.phase else {
            Issue.record("Expected .failed, got \(model.phase)")
            return
        }
    }

    // MARK: Video

    @Test func findInVideoForwardsProgressThenResults() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let video = folder.url.appendingPathComponent("original.mov")
        try Data(repeating: 1, count: 16).write(to: video)
        let gate = ScanGate()
        let found = VINCandidate(vin: honda, tier: .textValid, source: .video(seconds: 3), confidence: 0.9)
        let finder = ScanFinder(result: [found], reports: [(1, 3), (2, 3)], gate: gate)
        let model = makeModel(finder: finder, video: video, duration: 3)
        #expect(model.canFindInVideo)
        let task = Task { await model.findInVideo() }
        await gate.waitForArrivals(1)
        await waitUntil { model.phase == .searchingVideo(done: 2, total: 3) }
        #expect(model.phase == .searchingVideo(done: 2, total: 3))
        #expect(model.isBusy)
        await gate.open()
        await task.value
        #expect(model.phase == .results)
        #expect(model.candidates == [found])
        // A progress report that arrives after the results never puts the sheet back to "searching".
        finder.progress?(3, 3)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.phase == .results)
    }

    @Test func progressNeverStepsBackwards() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let video = folder.url.appendingPathComponent("original.mov")
        try Data(repeating: 1, count: 16).write(to: video)
        let gate = ScanGate()
        let finder = ScanFinder(gate: gate)
        let model = makeModel(finder: finder, video: video, duration: 5)
        let task = Task { await model.findInVideo() }
        await gate.waitForArrivals(1)
        finder.progress?(3, 5)
        await waitUntil { model.phase == .searchingVideo(done: 3, total: 5) }
        #expect(model.phase == .searchingVideo(done: 3, total: 5))
        // A late, lower report ALONE: with no later report to overwrite it, only the guard keeps (3, 5).
        finder.progress?(2, 5)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(model.phase == .searchingVideo(done: 3, total: 5))
        // A higher one still advances.
        finder.progress?(4, 5)
        await waitUntil { model.phase == .searchingVideo(done: 4, total: 5) }
        #expect(model.phase == .searchingVideo(done: 4, total: 5))
        await gate.open()
        await task.value
    }

    @Test func aLateProgressOrResultAfterCancelChangesNothing() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let video = folder.url.appendingPathComponent("original.mov")
        try Data(repeating: 1, count: 16).write(to: video)
        let gate = ScanGate()
        let found = VINCandidate(vin: honda, tier: .barcodeValid, source: .video(seconds: 1), confidence: nil)
        let finder = ScanFinder(result: [found], reports: [(1, 5)], gate: gate)
        let model = makeModel(finder: finder, video: video, duration: 5)
        let task = Task { await model.findInVideo() }
        await gate.waitForArrivals(1)
        model.cancel()
        #expect(model.phase == .idle)
        finder.progress?(4, 5)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.phase == .idle)
        await gate.open()
        await task.value
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.phase == .idle)
        #expect(model.candidates.isEmpty)
    }

    @Test func resetDuringAVideoSearchWinsOverItsLateResult() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let video = folder.url.appendingPathComponent("original.mov")
        try Data(repeating: 1, count: 16).write(to: video)
        let gate = ScanGate()
        let found = VINCandidate(vin: honda, tier: .textValid, source: .video(seconds: 1), confidence: nil)
        let model = makeModel(finder: ScanFinder(result: [found], gate: gate), video: video, duration: 5)
        let task = Task { await model.findInVideo() }
        await gate.waitForArrivals(1)
        model.reset()
        await gate.open()
        await task.value
        #expect(model.phase == .idle)
        #expect(model.candidates.isEmpty)
    }

    @Test func canFindInVideoNeedsAnExistingVideoWithADuration() throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let video = folder.url.appendingPathComponent("original.mov")
        try Data(repeating: 1, count: 16).write(to: video)
        let missing = folder.url.appendingPathComponent("missing.mov")
        #expect(makeModel(video: nil, duration: 10).canFindInVideo == false)
        #expect(makeModel(video: video, duration: 0).canFindInVideo == false)
        #expect(makeModel(video: video, duration: nil).canFindInVideo == false)
        #expect(makeModel(video: missing, duration: 10).canFindInVideo == false)
        #expect(makeModel(video: video, duration: 10).canFindInVideo == true)
    }

    @Test func findInVideoWithoutAVideoDoesNothing() async {
        let finder = ScanFinder()
        let model = makeModel(finder: finder, video: nil, duration: 10)
        await model.findInVideo()
        #expect(finder.callCount == 0)
        #expect(model.phase == .idle)
    }

    @Test(arguments: [0, 1])
    func videoErrorsArePlainTextWithoutPaths(kind: Int) async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let video = folder.url.appendingPathComponent("secret-original.mov")
        try Data(repeating: 1, count: 16).write(to: video)
        let error: any Error = kind == 0
            ? MediaError.noVideoTrack
            : NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError, userInfo: [
                NSFilePathErrorKey: video.path, NSLocalizedDescriptionKey: "No file at \(video.path)",
            ])
        let model = makeModel(finder: ScanFinder(error: error), video: video, duration: 5)
        await model.findInVideo()
        guard case .failed(let text) = model.phase else {
            Issue.record("Expected .failed, got \(model.phase)")
            return
        }
        #expect(!text.isEmpty)
        #expect(!text.contains("secret-original"))
        #expect(!text.contains(folder.url.lastPathComponent))
        #expect(!text.contains("/"))
    }

    @Test func anEmptyVideoSearchIsNoResult() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let video = folder.url.appendingPathComponent("original.mov")
        try Data(repeating: 1, count: 16).write(to: video)
        let model = makeModel(finder: ScanFinder(result: []), video: video, duration: 5)
        await model.findInVideo()
        #expect(model.phase == .noResult)
    }

    // MARK: Camera

    @Test(arguments: [CameraAccess.available, .notDetermined, .notAvailable, .denied, .restricted])
    func cameraStateIsExposed(state: CameraAccess) {
        #expect(makeModel(camera: FakeCamera(state)).cameraAccess == state)
    }

    @Test func requestCameraAsksOnceWhenNotDetermined() async {
        let camera = FakeCamera(.notDetermined)
        let model = makeModel(camera: camera)
        async let first = model.requestCameraIfNeeded()
        async let second = model.requestCameraIfNeeded()
        let answers = await [first, second]
        #expect(answers == [true, true])
        #expect(await model.requestCameraIfNeeded())
        #expect(camera.requestCount == 1)
        #expect(model.cameraAccess == .available)
    }

    @Test func firstAndJoiningCallersAgreeWhenAGrantStillLeavesTheCameraUnusable() async {
        let camera = FakeCamera(.notDetermined, grants: true, stateAfterGrant: .restricted)
        let model = makeModel(camera: camera)
        async let first = model.requestCameraIfNeeded()
        async let second = model.requestCameraIfNeeded()
        let answers = await [first, second]
        #expect(answers == [false, false])
        #expect(camera.requestCount == 1)
        #expect(model.cameraAccess == .restricted)
    }

    @Test func aRefusedRequestReadsDenied() async {
        let camera = FakeCamera(.notDetermined, grants: false)
        let model = makeModel(camera: camera)
        #expect(await model.requestCameraIfNeeded() == false)
        #expect(model.cameraAccess == .denied)
    }

    @Test(arguments: [CameraAccess.notAvailable, .denied, .restricted])
    func requestCameraNeverAsksWhenItCannotHelp(state: CameraAccess) async {
        let camera = FakeCamera(state)
        let model = makeModel(camera: camera)
        #expect(await model.requestCameraIfNeeded() == false)
        #expect(camera.requestCount == 0)
    }

    @Test func requestCameraWhenAvailableIsTrueWithoutAsking() async {
        let camera = FakeCamera(.available)
        #expect(await makeModel(camera: camera).requestCameraIfNeeded())
        #expect(camera.requestCount == 0)
    }

    // MARK: Pick and reset

    @Test func pickSetsTheVerifyNoteByTier() {
        let model = makeModel()
        let tiers: [(VINCandidate.Tier, String?)] = [
            (.barcodeValid, nil),
            (.textValid, nil),
            (.textValidAfterOIQMapping, "Check these characters against the car before you look it up."),
            (.textValidAfterOneSwap, "Check these characters against the car before you look it up."),
            (.checksumMismatchNearVIN, "The check digit doesn't match: confirm this VIN manually."),
        ]
        for (tier, note) in tiers {
            let candidate = VINCandidate(vin: honda, tier: tier, source: .photo, confidence: nil)
            #expect(model.pick(candidate) == honda)
            #expect(model.verifyNote == note)
        }
        model.verifyNote = nil
        #expect(model.verifyNote == nil)
    }

    @Test func aNewScanKeepsTheVerifyNoteOfTheVINInTheField() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let video = folder.url.appendingPathComponent("original.mov")
        try Data(repeating: 1, count: 16).write(to: video)
        let found = VINCandidate(vin: honda, tier: .textValid, source: .video(seconds: 1), confidence: nil)
        let model = makeModel(finder: ScanFinder(result: [found]), video: video, duration: 5)
        let swapped = VINCandidate(vin: otherVIN, tier: .textValidAfterOneSwap, source: .photo, confidence: nil)
        _ = model.pick(swapped)
        let note = try #require(model.verifyNote)
        // Starting a search leaves the note (the field still holds the unchecked VIN) ...
        await model.findInVideo()
        #expect(model.phase == .results)
        #expect(model.verifyNote == note)
        // ... a photo scan too ...
        await model.scan(data: photoData())
        #expect(model.verifyNote == note)
        // ... picking a verified candidate clears it, and so does reset().
        _ = model.pick(found)
        #expect(model.verifyNote == nil)
        _ = model.pick(swapped)
        model.reset()
        #expect(model.verifyNote == nil)
    }

    @Test func resetClearsEverything() async {
        let model = makeModel(reader: ScanReader(items: textItems(honda)))
        await model.scan(data: photoData())
        _ = model.pick(VINCandidate(vin: honda, tier: .textValidAfterOneSwap, source: .photo, confidence: nil))
        model.reset()
        #expect(model.phase == .idle)
        #expect(model.candidates.isEmpty)
        #expect(model.verifyNote == nil)
    }

    // MARK: Privacy

    @Test func aScanWritesNothingAndOnlyTheConfirmedVINReachesVehicleJSON() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let beforeScratch = files(under: folder.url)
        let beforeDocuments = files(under: documents)

        let reader = ScanReader(items: textItems("VIN \(honda)", noiseLine, otherVIN))
        let model = makeModel(reader: reader)
        await model.scan(data: photoData())
        #expect(model.phase == .results)
        #expect(Set(model.candidates.map(\.vin)) == [honda, otherVIN])
        let photo = UIImage(cgImage: VINTestImages.cgImage(width: 80, height: 40), scale: 1, orientation: .up)
        await model.scan(camera: photo)
        #expect(files(under: folder.url) == beforeScratch)
        #expect(files(under: documents) == beforeDocuments)

        // A failure never carries the recognized text.
        let failing = makeModel(reader: ScanReader(error: LeakyError(text: noiseLine)))
        await failing.scan(data: photoData())
        if case .failed(let text) = failing.phase {
            #expect(!text.contains("ZEBRAQUARTZ"))
        } else {
            Issue.record("Expected .failed, got \(failing.phase)")
        }

        // Confirm one candidate and look it up through the existing vehicle path.
        let chosen = try #require(model.candidates.first { $0.vin == honda })
        let store = FileInspectionStore(root: folder.url.appendingPathComponent("Inspections"))
        let source = folder.url.appendingPathComponent("source.mov")
        try Data(repeating: 7, count: 2_000).write(to: source)
        let run = try await store.createRun(copying: source, durationSeconds: 60).id
        let vehicle = VehicleViewModel(runID: run, store: store, provider: ScanVehicleProvider())
        vehicle.vinText = model.pick(chosen)
        await vehicle.lookUp()
        let saved = try #require(try await store.read(.vehicle, run: run))
        let json = try #require(String(data: saved, encoding: .utf8))
        #expect(json.contains(honda))
        #expect(!json.contains(otherVIN))
        #expect(!json.contains("ZEBRAQUARTZ"))
        #expect(!json.lowercased().contains("candidate"))
    }

    // MARK: Run scan source

    @Test func aFailedStateReadIsRetriedSoFindInVideoCanAppear() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let inner = FileInspectionStore(root: folder.url.appendingPathComponent("Inspections"))
        let clip = folder.url.appendingPathComponent("source.mov")
        try Data(repeating: 7, count: 2_000).write(to: clip)
        let run = try await inner.createRun(copying: clip, durationSeconds: 60).id
        let store = FailFirstStateStore(inner)
        let source = RunScanSource(runID: run, store: store, makeScanModel: { url, seconds in
            makeModel(video: url, duration: seconds)
        })

        await source.resolve()
        let first = try #require(source.scan)
        #expect(!source.isResolved)
        #expect(!first.canFindInVideo, "No video info yet, but photo scans still work")

        await source.resolve()
        let second = try #require(source.scan)
        #expect(source.isResolved)
        #expect(second !== first)
        #expect(second.canFindInVideo)

        // Resolved: later calls neither read nor rebuild.
        await source.resolve()
        #expect(source.scan === second)
        #expect(store.readCount == 2)
    }

    @Test func aModelWithAVerifyNoteOrCandidatesIsNotReplacedOnRetry() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let inner = FileInspectionStore(root: folder.url.appendingPathComponent("Inspections"))
        let clip = folder.url.appendingPathComponent("source.mov")
        try Data(repeating: 7, count: 2_000).write(to: clip)
        let run = try await inner.createRun(copying: clip, durationSeconds: 60).id

        // A verify note under the field (an unchecked VIN is still there): keep the model and its note.
        let store = FailFirstStateStore(inner)
        let source = RunScanSource(runID: run, store: store, makeScanModel: { url, seconds in
            makeModel(reader: ScanReader(items: textItems(honda)), video: url, duration: seconds)
        })
        await source.resolve()
        let first = try #require(source.scan)
        _ = first.pick(VINCandidate(vin: honda, tier: .textValidAfterOneSwap, source: .photo, confidence: nil))
        let note = try #require(first.verifyNote)
        await source.resolve()
        #expect(source.scan === first)
        #expect(source.scan?.verifyNote == note)
        #expect(!source.isResolved)
        // Once the note is gone, the next resolve rebuilds with the video info.
        first.reset()
        await source.resolve()
        #expect(source.scan !== first)
        #expect(source.isResolved)
        #expect(source.scan?.canFindInVideo == true)

        // Candidates on screen: keep the model too.
        let store2 = FailFirstStateStore(inner)
        let source2 = RunScanSource(runID: run, store: store2, makeScanModel: { url, seconds in
            makeModel(reader: ScanReader(items: textItems(honda)), video: url, duration: seconds)
        })
        await source2.resolve()
        let withCandidates = try #require(source2.scan)
        await withCandidates.scan(data: photoData())
        #expect(!withCandidates.candidates.isEmpty)
        await source2.resolve()
        #expect(source2.scan === withCandidates)
        #expect(!source2.isResolved)
    }
}

// MARK: - Automatic search and the card line

@MainActor @Suite(.timeLimit(.minutes(1)))
struct AutomaticVINSearchTests {
    private func video(in folder: ScratchFolder) throws -> URL {
        let url = folder.url.appendingPathComponent("original.mov")
        try Data(repeating: 1, count: 16).write(to: url)
        return url
    }

    private func found(_ tier: VINCandidate.Tier = .textValid) -> VINCandidate {
        VINCandidate(vin: honda, tier: tier, source: .video(seconds: 2), confidence: nil)
    }

    @Test func runsOnceWhenIdleWithVideoAndNoSavedVIN() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let finder = ScanFinder(result: [found(.barcodeValid)])
        let model = makeModel(finder: finder, video: try video(in: folder), duration: 5)
        await model.searchVideoAutomatically(hasSavedVIN: false)
        #expect(finder.callCount == 1)
        #expect(model.candidates.map(\.vin) == [honda])
        #expect(model.cardLine == .found)
    }

    @Test func doesNothingWhenAVINIsSaved() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let finder = ScanFinder(result: [found()])
        let model = makeModel(finder: finder, video: try video(in: folder), duration: 5)
        await model.searchVideoAutomatically(hasSavedVIN: true)
        #expect(finder.callCount == 0)
        #expect(model.cardLine == nil)
    }

    @Test func doesNothingWithoutAnOriginalVideo() async {
        let finder = ScanFinder(result: [found()])
        let model = makeModel(finder: finder, video: nil, duration: 5)
        await model.searchVideoAutomatically(hasSavedVIN: false)
        #expect(finder.callCount == 0)
        #expect(model.phase == .idle)
    }

    @Test func doesNothingWhenBusyOrAlreadyHoldingResults() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let gate = ScanGate()
        let finder = ScanFinder(result: [found()], gate: gate)
        let model = makeModel(finder: finder, video: try video(in: folder), duration: 5)
        let manual = Task { await model.findInVideo() }
        await gate.waitForArrivals(1)
        await model.searchVideoAutomatically(hasSavedVIN: false)
        #expect(finder.callCount == 1, "A running manual search is not started again")
        await gate.open()
        await manual.value
        #expect(model.phase == .results)
        await model.searchVideoAutomatically(hasSavedVIN: false)
        #expect(finder.callCount == 1, "Existing results are not replaced by a second search")
        #expect(model.candidates == [found()])
    }

    @Test func cardLineFollowsTheSearch() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let gate = ScanGate()
        let model = makeModel(finder: ScanFinder(result: [found()], gate: gate), video: try video(in: folder), duration: 5)
        #expect(model.cardLine == nil)
        let task = Task { await model.searchVideoAutomatically(hasSavedVIN: false) }
        await gate.waitForArrivals(1)
        #expect(model.cardLine == .searching)
        await gate.open()
        await task.value
        #expect(model.cardLine == .found)
        model.reset()
        #expect(model.cardLine == nil, "Picking a candidate resets the model, so the line goes away")
    }

    @Test func cardLineStaysQuietWithoutAUsableCandidate() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let url = try video(in: folder)

        let empty = makeModel(finder: ScanFinder(result: []), video: url, duration: 5)
        await empty.searchVideoAutomatically(hasSavedVIN: false)
        #expect(empty.phase == .noResult)
        #expect(empty.cardLine == nil)

        let failing = makeModel(finder: ScanFinder(error: MediaError.noVideoTrack), video: url, duration: 5)
        await failing.searchVideoAutomatically(hasSavedVIN: false)
        #expect(failing.cardLine == nil)

        let mismatchOnly = makeModel(
            finder: ScanFinder(result: [found(.checksumMismatchNearVIN)]), video: url, duration: 5)
        await mismatchOnly.searchVideoAutomatically(hasSavedVIN: false)
        #expect(mismatchOnly.phase == .results)
        #expect(mismatchOnly.cardLine == .needsChecking, "A VIN-like read that fails its check digit is mentioned")

        let mixed = makeModel(
            finder: ScanFinder(result: [found(.checksumMismatchNearVIN), found(.textValid)]), video: url, duration: 5)
        await mixed.searchVideoAutomatically(hasSavedVIN: false)
        #expect(mixed.cardLine == .found)
    }

    private func searched(_ result: [VINCandidate], in folder: ScratchFolder) async throws -> VINScanViewModel {
        let model = makeModel(finder: ScanFinder(result: result), video: try video(in: folder), duration: 5)
        await model.searchVideoAutomatically(hasSavedVIN: false)
        return model
    }

    private func candidate(
        _ vin: String, _ tier: VINCandidate.Tier, source: VINCandidate.Source = .video(seconds: 2)
    ) -> VINCandidate {
        VINCandidate(vin: vin, tier: tier, source: source, confidence: nil)
    }

    @Test func aSingleCleanReadIsTakenOnceForLoading() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        for tier in [VINCandidate.Tier.barcodeValid, .textValid] {
            let model = try await searched([candidate(honda, tier)], in: folder)
            #expect(model.cardLine == .found, "Before it is loaded the line still invites a review")
            #expect(model.takeVINToLoad() == honda)
            #expect(model.autoLoadedVIN == honda)
            #expect(model.cardLine == .loadedFromVideo)
            #expect(model.takeVINToLoad() == nil, "It is loaded once")
            model.reset()
            #expect(model.autoLoadedVIN == nil)
            #expect(model.cardLine == nil)
        }
    }

    @Test func anOIQMappedReadWithAPossibleYearIsLoadedWhateverTheFrameCount() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        for frames in [1, 3] {
            let read = VINCandidate(
                vin: honda, tier: .textValidAfterOIQMapping, source: .video(seconds: 1.5), seenInFrames: frames,
                confidence: 0.9)
            let model = try await searched([read], in: folder)
            #expect(model.cardLine == .found, "frames \(frames)")
            #expect(model.takeVINToLoad() == honda, "frames \(frames)")
        }
    }

    @Test func anOIQMappedReadWithAnImpossibleYearWaits() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        // Position 10 is the model year; I, O, Q, U, Z and 0 never occur there.
        for year in ["U", "Z", "0", "I", "O", "Q"] {
            let vin = "1HGCM8263" + year + "A004352"
            let read = VINCandidate(vin: vin, tier: .textValidAfterOIQMapping, source: .video(seconds: 1.5), confidence: 0.9)
            let model = try await searched([read], in: folder)
            #expect(model.takeVINToLoad() == nil, "year \(year)")
            #expect(model.cardLine == .needsChecking, "year \(year)")
        }
    }

    @Test func aRivalOrSwappedReadStillBlocksAnOIQMappedLoad() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let mapped = candidate(honda, .textValidAfterOIQMapping)
        let rival = try await searched([mapped, candidate(otherVIN, .textValid)], in: folder)
        #expect(rival.takeVINToLoad() == nil, "A second VIN is left to the mechanic")
        let swap = try await searched([candidate(honda, .textValidAfterOneSwap)], in: folder)
        #expect(swap.takeVINToLoad() == nil, "A swapped letter always waits")
    }

    @Test func aCheckDigitGuessBesideTheCleanReadIsIgnored() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let model = try await searched(
            [candidate(honda, .barcodeValid), candidate(otherVIN, .checksumMismatchNearVIN)], in: folder)
        #expect(model.takeVINToLoad() == honda)
    }

    @Test func nothingIsLoadedWhenTheReadIsNotClean() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let cases: [[VINCandidate]] = [
            [candidate(otherVIN, .textValidAfterOneSwap)],
            [candidate("1HGCM8263UA004352", .textValidAfterOIQMapping)],
            [candidate(otherVIN, .checksumMismatchNearVIN)],
            [candidate(honda, .textValid), candidate(otherVIN, .textValid)],
            [candidate(honda, .barcodeValid), candidate(otherVIN, .textValidAfterOneSwap)],
            [candidate(honda, .barcodeValid, source: .photo)],
        ]
        for result in cases {
            let model = try await searched(result, in: folder)
            #expect(model.takeVINToLoad() == nil, "\(result.map(\.tier))")
            #expect(model.autoLoadedVIN == nil)
        }
        #expect(makeModel().takeVINToLoad() == nil, "No search, nothing to load")
    }

    @Test func theCardLineSaysWhenAVINNeedsChecking() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let swapped = try await searched([candidate(otherVIN, .textValidAfterOneSwap)], in: folder)
        #expect(swapped.cardLine == .needsChecking)
        let mapped = try await searched([candidate("1HGCM8263UA004352", .textValidAfterOIQMapping)], in: folder)
        #expect(mapped.cardLine == .needsChecking)
        let mismatch = try await searched([candidate(otherVIN, .checksumMismatchNearVIN)], in: folder)
        #expect(mismatch.cardLine == .needsChecking)
        let two = try await searched([candidate(honda, .textValid), candidate(otherVIN, .barcodeValid)], in: folder)
        #expect(two.cardLine == .found, "Two clean VINs are left to the mechanic")
        let cleanPlusSwap = try await searched(
            [candidate(honda, .barcodeValid), candidate(otherVIN, .textValidAfterOneSwap)], in: folder)
        #expect(cleanPlusSwap.cardLine == .found)
    }

    @Test func dismissingTheCandidatesKeepsTheLoadedFromVideoLine() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let loaded = try await searched([candidate(honda, .barcodeValid)], in: folder)
        #expect(loaded.takeVINToLoad() == honda)
        loaded.dismissCandidates()
        #expect(loaded.candidates.isEmpty)
        #expect(loaded.cardLine == .loadedFromVideo)
        #expect(loaded.takeVINToLoad() == nil, "Not loaded twice")

        let typed = try await searched([candidate(honda, .barcodeValid)], in: folder)
        typed.dismissCandidates()
        #expect(typed.cardLine == nil)
    }

    @Test func oneCleanPhotoReadIsHandedOutOnce() async throws {
        let model = makeModel(reader: ScanReader(items: textItems("VIN \(honda)")))
        await model.scan(data: photoData())
        #expect(model.takePhotoVINToLoad() == honda)
        #expect(model.takePhotoVINToLoad() == nil, "Once")
    }

    @Test func aDoubtfulPhotoReadOrAVideoReadIsNotAPhotoLoad() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let swapped = try await searched([candidate(otherVIN, .textValidAfterOneSwap, source: .photo)], in: folder)
        #expect(swapped.takePhotoVINToLoad() == nil)
        let two = try await searched(
            [candidate(honda, .textValid, source: .photo), candidate(otherVIN, .textValid, source: .photo)], in: folder)
        #expect(two.takePhotoVINToLoad() == nil)
        let video = try await searched([candidate(honda, .barcodeValid)], in: folder)
        #expect(video.takePhotoVINToLoad() == nil)
    }

    @Test func theLineTextsAreFixed() {
        #expect(VINScanViewModel.needsCheckingLineText == "A VIN was found in the video but needs checking. Tap to review.")
        #expect(VINScanViewModel.loadedLineText == "VIN read from the video. Check it against the car.")
    }

    @Test func aPhotoScanIsNotAnnouncedAsFoundInVideo() async throws {
        let model = makeModel(reader: ScanReader(items: textItems("VIN \(honda)")))
        await model.scan(data: photoData())
        #expect(model.phase == .results)
        #expect(model.candidates.first?.source == .photo)
        #expect(model.cardLine == nil)
    }

    @Test func theTriggerNeedsAFreshRunALoadedReportAndAnUncancelledTask() {
        let start = VINScanViewModel.shouldSearchAutomatically
        #expect(start(true, true, false))
        #expect(!start(false, true, false), "A report opened from Home never searches by itself")
        #expect(!start(true, false, false), "A report that failed to load does not")
        #expect(!start(true, true, true), "Neither does one the mechanic already left")
    }

    @Test func cancellingDuringTheSearchPublishesNothing() async throws {
        let folder = ScratchFolder()
        defer { folder.cleanUp() }
        let gate = ScanGate()
        let model = makeModel(finder: ScanFinder(result: [found()], gate: gate), video: try video(in: folder), duration: 5)
        let task = Task { await model.searchVideoAutomatically(hasSavedVIN: false) }
        await gate.waitForArrivals(1)
        model.cancel()
        await gate.open()
        await task.value
        #expect(model.candidates.isEmpty)
        #expect(model.cardLine == nil)
        #expect(model.phase == .idle)
    }
}
