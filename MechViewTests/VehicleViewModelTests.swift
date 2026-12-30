import Foundation
import MechViewKit
import Testing
@testable import MechView

// MARK: - Fake provider

/// Scripted `VehicleDataProvider`. Each call takes the next scripted outcome (the last one repeats);
/// `recallsUnderDecodedName` takes its outcome from the recalls script too.
/// With `holdsCalls`, every call parks at a gate until `release()`, so a test can look at the view
/// model and the store while a request is in flight. The gate is cancellation-aware (cancelling the
/// caller lets it go at once) and bounded: a call parked for `gateLimit` without being released or
/// cancelled records an issue and goes on, so a regression fails the test instead of hanging the run
/// (the suite's `.timeLimit` cannot reach the view model's own unstructured task).
private actor FakeVehicleProvider: VehicleDataProvider {
    enum DecodeOutcome: Sendable { case success(VehicleInfo), failure(any Error) }
    enum RecallsOutcome: Sendable { case success(RecallLookup), failure(any Error) }

    static let gateLimit: Duration = .seconds(10)

    private var decodeScript: [DecodeOutcome]
    private var recallsScript: [RecallsOutcome]
    private(set) var decodeCalls: [String] = []
    private(set) var recallsCalls: [String?] = []
    private(set) var decodedNameCalls = 0
    private var holdsCalls: Bool
    private var parked: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var arrived = 0

    init(decode: [DecodeOutcome] = [], recalls: [RecallsOutcome] = [], holdsCalls: Bool = false) {
        self.decodeScript = decode
        self.recallsScript = recalls
        self.holdsCalls = holdsCalls
    }

    func decode(_ vin: VIN, modelYear: String?) async throws -> VehicleInfo {
        decodeCalls.append(vin.value)
        await gate()
        let outcome = decodeScript.count > 1 ? decodeScript.removeFirst() : decodeScript.first
        switch outcome {
        case .success(let info)?: return info
        case .failure(let error)?: throw error
        case nil: return vehicle(vin: vin.value)
        }
    }

    func recalls(for vehicle: VehicleInfo, modelOverride: String?) async throws -> RecallLookup {
        recallsCalls.append(modelOverride)
        return try await nextRecalls()
    }

    func recallsUnderDecodedName(for vehicle: VehicleInfo) async throws -> RecallLookup {
        decodedNameCalls += 1
        return try await nextRecalls()
    }

    private func nextRecalls() async throws -> RecallLookup {
        await gate()
        let outcome = recallsScript.count > 1 ? recallsScript.removeFirst() : recallsScript.first
        switch outcome {
        case .success(let lookup)?: return lookup
        case .failure(let error)?: throw error
        case nil: return lookup(.checked)
        }
    }

    private func gate() async {
        arrived += 1
        guard holdsCalls else { return }
        let id = UUID()
        Task { [weak self] in
            try? await Task.sleep(for: Self.gateLimit)
            await self?.expire(id)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                parked[id] = continuation
                if Task.isCancelled { unpark(id) }
            }
        } onCancel: {
            Task { await self.unpark(id) }
        }
    }

    private func unpark(_ id: UUID) {
        parked.removeValue(forKey: id)?.resume()
    }

    private func expire(_ id: UUID) {
        guard let waiter = parked.removeValue(forKey: id) else { return }
        Issue.record("A gated provider call was never released or cancelled")
        waiter.resume()
    }

    /// Bounded (about two seconds): a call that never comes fails the test's expectations instead of hanging.
    func waitForCalls(_ count: Int) async {
        for _ in 0..<400 where arrived < count { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Lets every parked call go on, and stops parking new ones.
    func release() {
        holdsCalls = false
        releaseParked()
    }

    /// Lets the parked calls go on but keeps parking later ones.
    func releaseParked() {
        for waiter in parked.values { waiter.resume() }
        parked = [:]
    }
}

// MARK: - Builders

private let validVIN = "1HGCM82633A004352"
private let otherValidVIN = "11111111111111111"
private let badChecksumVIN = "1HGCM82643A004352"

private func vehicle(
    vin: String = validVIN, trusted: Bool = true, codes: [String] = ["0"], errorText: String = "",
    suggestedVIN: String = "", model: String = "Accord"
) -> VehicleInfo {
    VehicleInfo(
        vin: vin, modelYear: "2003", make: "HONDA", model: model, trim: "EX", bodyClass: "Coupe",
        engine: "6 cyl 3.0 L", driveType: "FWD", plantCountry: "UNITED STATES", errorCodes: codes,
        errorText: errorText, suggestedVIN: suggestedVIN, trusted: trusted, decodedAt: Date(timeIntervalSince1970: 0))
}

private func recall(_ number: String) -> Recall {
    Recall(
        campaignNumber: number, component: "AIR BAGS", summary: "Inflator may rupture.", consequence: "Injury.",
        remedy: "Replace.", reportReceivedDateText: "01/02/2020", reportReceivedDate: nil, manufacturer: "Honda",
        notes: nil, parkIt: false, parkOutSide: false, overTheAirUpdate: false)
}

private func lookup(_ status: RecallLookup.Status, model: String = "Accord", recalls: [Recall] = []) -> RecallLookup {
    RecallLookup(
        status: status, queriedMake: "HONDA", queriedModel: model, queriedYear: "2003", recalls: recalls,
        fetchedAt: Date(timeIntervalSince1970: 0))
}

// MARK: - Rig

private struct VehicleRig {
    let folder: URL
    let store: FileInspectionStore

    init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("vehicle-vm-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = FileInspectionStore(root: folder.appendingPathComponent("Inspections"))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    func makeRun(_ change: @Sendable (inout RunState) -> Void = { _ in }) async throws -> UUID {
        let source = folder.appendingPathComponent("source-\(UUID().uuidString).mov")
        try Data(repeating: 7, count: 2_000).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let created = try await store.createRun(copying: source, durationSeconds: 60)
        try await store.update(created.id, change)
        return created.id
    }

    func savedRecord(_ run: UUID) async throws -> VehicleRecord? {
        guard let data = try await store.read(.vehicle, run: run) else { return nil }
        return try JSONDecoder().decode(VehicleRecord.self, from: data)
    }

    func save(_ record: VehicleRecord, run: UUID) async throws {
        try await store.write(try JSONEncoder().encode(record), .vehicle, run: run)
    }
}

/// Switches for `ControlledStore`: failing writes, and parking one `vehicle.json` read AFTER it has
/// read the disk (so the data it returns is stale by the time it is released).
private actor StoreControls {
    private(set) var failWrites = false
    private var parkNextVehicleRead = false
    private var parked: CheckedContinuation<Void, Never>?
    private(set) var isParked = false

    func setFailWrites(_ fail: Bool) { failWrites = fail }
    func armParkedVehicleRead() { parkNextVehicleRead = true }

    func parkIfArmed() async {
        guard parkNextVehicleRead else { return }
        parkNextVehicleRead = false
        isParked = true
        await withCheckedContinuation { parked = $0 }
    }

    /// Bounded (about two seconds).
    func waitUntilParked() async {
        for _ in 0..<400 where !isParked { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func releaseRead() {
        isParked = false
        parked?.resume()
        parked = nil
    }
}

private struct WriteFailed: Error {}

/// A real store behind `StoreControls`.
private struct ControlledStore: InspectionStore {
    let base: FileInspectionStore
    let controls = StoreControls()

    func createRun(copying source: URL, durationSeconds: Double) async throws -> RunState {
        try await base.createRun(copying: source, durationSeconds: durationSeconds)
    }
    func state(for run: UUID) async throws -> RunState { try await base.state(for: run) }
    func save(_ state: RunState) async throws { try await base.save(state) }
    func update(_ run: UUID, _ change: @Sendable (inout RunState) -> Void) async throws -> RunState {
        try await base.update(run, change)
    }
    func write(_ data: Data, _ file: RunFile, run: UUID) async throws {
        if await controls.failWrites { throw WriteFailed() }
        try await base.write(data, file, run: run)
    }
    func read(_ file: RunFile, run: UUID) async throws -> Data? {
        let data = try await base.read(file, run: run)
        if file == .vehicle { await controls.parkIfArmed() }
        return data
    }
    nonisolated func url(for file: RunFile, run: UUID) -> URL { base.url(for: file, run: run) }
    func listRuns() async throws -> [RunState] { try await base.listRuns() }
    func removeDerivedFiles(revision: Int, run: UUID) async throws {
        try await base.removeDerivedFiles(revision: revision, run: run)
    }
    func beginRevision(for run: UUID, config: GeminiRunConfig) async throws -> Int {
        try await base.beginRevision(for: run, config: config)
    }
}

/// Lets the main actor run until `condition` holds (at most about two seconds).
@MainActor
private func waitUntil(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
}

// MARK: - Tests

/// Every test here parks fakes at gates; the limit makes a regressed guard fail instead of hanging the run.
@MainActor @Suite(.timeLimit(.minutes(1)))
struct VehicleViewModelTests {
    // MARK: Fix round 1

    @Test func retryAfterSaveFailureNeverSendsAnUnoverriddenBadVIN() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let store = ControlledStore(base: rig.store)
        let provider = FakeVehicleProvider(decode: [.success(vehicle(vin: badChecksumVIN, trusted: false, codes: ["1"]))])
        let model = VehicleViewModel(runID: run, store: store, provider: provider)
        model.vinText = badChecksumVIN

        // Without the override: the save fails, the retry saves it but sends nothing.
        await store.controls.setFailWrites(true)
        await model.lookUp()
        guard case .failed = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(model.canRetry)
        await store.controls.setFailWrites(false)
        await model.retry()
        #expect(await provider.decodeCalls.isEmpty)
        #expect(model.phase == .idle)
        #expect(try await rig.savedRecord(run)?.enteredVIN == badChecksumVIN)

        // With the override: the retry does send it.
        await store.controls.setFailWrites(true)
        await model.lookUp(overrideCheck: true)
        #expect(model.canRetry)
        await store.controls.setFailWrites(false)
        await model.retry()
        #expect(await provider.decodeCalls == [badChecksumVIN])
        #expect(model.phase == .ready)
    }

    @Test func failedVINSaveKeepsThePreviousRecord() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let previous = VehicleRecord(
            enteredVIN: validVIN, vehicle: vehicle(), recalls: lookup(.checked), updatedAt: Date(timeIntervalSince1970: 0))
        try await rig.save(previous, run: run)
        let store = ControlledStore(base: rig.store)
        let provider = FakeVehicleProvider()
        let model = VehicleViewModel(runID: run, store: store, provider: provider)
        await model.load()

        model.vinText = otherValidVIN
        await store.controls.setFailWrites(true)
        await model.lookUp()

        guard case .failed = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(model.record == previous)
        #expect(try await rig.savedRecord(run) == previous)
        #expect(await provider.decodeCalls.isEmpty)
        #expect(model.savedVIN == validVIN)
        #expect(model.retryTargetsTypedVIN)  // the retry is for the VIN that failed to save, still typed
    }

    @Test func retryTargetFollowsTheTypedVIN() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let model = VehicleViewModel(
            runID: run, store: rig.store,
            provider: FakeVehicleProvider(decode: [.failure(VehicleLookupError.offline)]))
        #expect(!model.retryTargetsTypedVIN)  // nothing to retry
        model.vinText = validVIN
        await model.lookUp()
        #expect(model.canRetry)
        #expect(model.savedVIN == validVIN)
        #expect(model.retryTargetsTypedVIN)

        model.vinText = otherValidVIN
        #expect(!model.retryTargetsTypedVIN)
        #expect(model.savedVIN == validVIN)
        model.vinText = validVIN.lowercased()
        #expect(model.retryTargetsTypedVIN)
    }

    @Test func isUnverifiedCurrentFollowsTheShownDecodeAndTheField() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(decode: [.success(vehicle(vin: badChecksumVIN, trusted: false, codes: ["1"]))])
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        #expect(!model.isUnverifiedCurrent)  // nothing looked up
        model.vinText = badChecksumVIN
        await model.lookUp(overrideCheck: true)
        #expect(model.isUnverifiedCurrent)
        model.vinText = otherValidVIN  // the decode no longer belongs to the field
        #expect(!model.isUnverifiedCurrent)
        model.vinText = badChecksumVIN
        #expect(model.isUnverifiedCurrent)

        let trustedModel = VehicleViewModel(runID: run, store: rig.store, provider: FakeVehicleProvider())
        trustedModel.vinText = validVIN
        await trustedModel.lookUp()
        #expect(!trustedModel.isUnverifiedCurrent)
    }

    @Test func staleLoadNeverOverwritesANewerLookUp() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        try await rig.save(
            VehicleRecord(enteredVIN: validVIN, vehicle: vehicle(), recalls: lookup(.checked), updatedAt: Date()), run: run)
        let store = ControlledStore(base: rig.store)
        let model = VehicleViewModel(
            runID: run, store: store,
            provider: FakeVehicleProvider(decode: [.success(vehicle(vin: otherValidVIN))]))

        // The read has fetched the old file and is parked; a whole look-up runs meanwhile.
        await store.controls.armParkedVehicleRead()
        let loading = Task { await model.load() }
        await store.controls.waitUntilParked()
        model.vinText = otherValidVIN
        await model.lookUp()
        #expect(model.record?.vehicle?.vin == otherValidVIN)

        await store.controls.releaseRead()
        await loading.value
        #expect(model.record?.vehicle?.vin == otherValidVIN)
        #expect(model.vinText == otherValidVIN)
        #expect(model.phase == .ready)
    }

    // MARK: Saving first
    // MARK: Saving first

    @Test func savesTheVINBeforeAnyNetworkCall() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(holdsCalls: true)
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN

        let task = Task { await model.lookUp() }
        await provider.waitForCalls(1)
        #expect(await provider.decodeCalls == [validVIN])
        // The decode is parked: the VIN is already on disk and in the scope.
        let saved = try #require(try await rig.savedRecord(run))
        #expect(saved.enteredVIN == validVIN)
        #expect(saved.vehicle == nil)
        #expect(try await rig.store.state(for: run).scope?.vehicleId == validVIN)
        #expect(model.phase == .checking)

        await provider.release()
        await task.value
        #expect(model.phase == .ready)
    }

    @Test func lookUpWithValidVINDecodesAndStoresRecord() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(
            decode: [.success(vehicle())],
            recalls: [.success(lookup(.checked, recalls: [recall("20V001000"), recall("21V002000")]))])
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN
        #expect(model.canLookUp)

        await model.lookUp()

        #expect(model.phase == .ready)
        #expect(model.record?.vehicle == vehicle())
        #expect(model.record?.recalls?.recalls.count == 2)
        #expect(model.warning == nil)
        #expect(model.recallsNote?.contains("not confirmed for this specific vehicle") == true)
        let saved = try #require(try await rig.savedRecord(run))
        #expect(saved == model.record)
        #expect(await provider.decodeCalls.count == 1)
        #expect(await provider.recallsCalls == [nil])
    }

    @Test func discardingAnEditPutsTheCarsVINBackInTheField() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(decode: [.success(vehicle())])
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)

        model.vinText = "1HG"
        model.discardVINEdit()
        #expect(model.vinText == "1HG", "With no car there is nothing to go back to")

        model.vinText = validVIN
        await model.lookUp()
        model.vinText = "1HGCM82633A00435"
        model.discardVINEdit()
        #expect(model.vinText == validVIN)
        #expect(await provider.decodeCalls.count == 1, "Nothing is sent")
    }

    @Test func setsScopeVehicleIdWithoutWipingOtherScopeFields() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }

        // A run with no scope at all gets one holding only the vehicle.
        let bare = try await rig.makeRun()
        let first = VehicleViewModel(runID: bare, store: rig.store, provider: FakeVehicleProvider())
        first.vinText = " 1hgcm8263-3a004352 "
        await first.lookUp()
        #expect(try await rig.store.state(for: bare).scope == InspectionScope(vehicleId: validVIN))

        // A run that already has scope fields keeps them.
        let scoped = try await rig.makeRun {
            $0.scope = InspectionScope(organizationId: "org-1", technicianId: "tech-9", repairOrderNumber: "RO-5")
        }
        let second = VehicleViewModel(runID: scoped, store: rig.store, provider: FakeVehicleProvider())
        second.vinText = validVIN
        await second.lookUp()
        let scope = try #require(try await rig.store.state(for: scoped).scope)
        #expect(scope.organizationId == "org-1")
        #expect(scope.technicianId == "tech-9")
        #expect(scope.repairOrderNumber == "RO-5")
        #expect(scope.vehicleId == validVIN)
    }

    // MARK: Trust and suggestions

    @Test func untrustedDecodeShowsWarningWithNHTSAText() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let nhtsaText = "6 - Incomplete VIN; 8 - No detailed data available currently"
        let info = vehicle(trusted: false, codes: ["6", "8"], errorText: nhtsaText)
        let model = VehicleViewModel(
            runID: run, store: rig.store, provider: FakeVehicleProvider(decode: [.success(info)]))
        model.vinText = validVIN

        await model.lookUp()

        #expect(model.phase == .ready)
        let warning = try #require(model.warning)
        #expect(warning.contains(nhtsaText))
        #expect(warning.contains("NHTSA couldn't confirm this VIN. Check these details against the car."))
        #expect(!warning.lowercased().contains("unverified"))
    }

    @Test func suggestedVINReplacesTheFieldOnlyWhenClean() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }

        // A placeholder-filled suggestion is never copied.
        let dirtyRun = try await rig.makeRun()
        let dirty = vehicle(vin: badChecksumVIN, trusted: false, codes: ["1"], suggestedVIN: "1HGCM826*3A00435!")
        let dirtyModel = VehicleViewModel(
            runID: dirtyRun, store: rig.store, provider: FakeVehicleProvider(decode: [.success(dirty)]))
        dirtyModel.vinText = badChecksumVIN
        await dirtyModel.lookUp(overrideCheck: true)
        #expect(dirtyModel.suggestedVIN == nil)
        dirtyModel.useSuggestedVIN()
        #expect(dirtyModel.vinText == badChecksumVIN)

        // A short suggestion is never copied either.
        let shortRun = try await rig.makeRun()
        let short = vehicle(vin: badChecksumVIN, trusted: false, codes: ["1"], suggestedVIN: "1HGCM8263")
        let shortModel = VehicleViewModel(
            runID: shortRun, store: rig.store, provider: FakeVehicleProvider(decode: [.success(short)]))
        shortModel.vinText = badChecksumVIN
        await shortModel.lookUp(overrideCheck: true)
        shortModel.useSuggestedVIN()
        #expect(shortModel.vinText == badChecksumVIN)

        // A clean 17-character suggestion replaces the field.
        let cleanRun = try await rig.makeRun()
        let clean = vehicle(vin: badChecksumVIN, trusted: false, codes: ["1"], suggestedVIN: validVIN)
        let cleanModel = VehicleViewModel(
            runID: cleanRun, store: rig.store, provider: FakeVehicleProvider(decode: [.success(clean)]))
        cleanModel.vinText = badChecksumVIN
        await cleanModel.lookUp(overrideCheck: true)
        #expect(cleanModel.suggestedVIN == validVIN)
        cleanModel.useSuggestedVIN()
        #expect(cleanModel.vinText == validVIN)
    }

    // MARK: Offline and retry

    @Test func fullyOfflineThenRetryDecodesAgain() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(
            decode: [.failure(VehicleLookupError.offline), .success(vehicle())],
            recalls: [.success(lookup(.checked))])
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN

        await model.lookUp()
        guard case .failed(let message) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(!message.isEmpty)
        #expect(!message.contains(validVIN))
        #expect(model.canRetry)
        #expect(try await rig.savedRecord(run)?.enteredVIN == validVIN)
        #expect(await provider.recallsCalls.isEmpty)

        await model.retry()

        #expect(model.phase == .ready)
        #expect(await provider.decodeCalls.count == 2)
        #expect(await provider.recallsCalls.count == 1)
        #expect(try await rig.savedRecord(run)?.vehicle == vehicle())
    }

    @Test func offlineRecallsThenRetryOnlyRetriesRecalls() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(
            decode: [.success(vehicle())],
            recalls: [.success(lookup(.notChecked(reason: "offline"))), .success(lookup(.checked, recalls: [recall("1")]))])
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN

        await model.lookUp()
        #expect(model.phase == .ready)
        #expect(model.recallsNote == "Recalls couldn't be checked (offline). "
            + "Check your connection and try again, or check nhtsa.gov/recalls.")
        #expect(model.recallsCardLine == "Recalls couldn't be checked (offline)")
        #expect(model.canRetry)

        await model.retry()

        #expect(await provider.decodeCalls.count == 1)
        #expect(await provider.recallsCalls.count == 2)
        #expect(model.record?.recalls?.status == .checked)
        #expect(model.record?.recalls?.recalls.count == 1)
        #expect(!model.canRetry)
    }

    @Test func callTwoSucceedsCallThreeFails() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(
            decode: [.success(vehicle())], recalls: [.success(lookup(.notChecked(reason: "timeout")))])
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN

        await model.lookUp()

        // The decode is kept on screen and on disk; only the recalls say they were not checked.
        #expect(model.phase == .ready)
        let saved = try #require(try await rig.savedRecord(run))
        #expect(saved.vehicle == vehicle())
        #expect(saved.recalls?.status == .notChecked(reason: "timeout"))
        #expect(model.recallsNote == "Recalls couldn't be checked (timeout). "
            + "Check your connection and try again, or check nhtsa.gov/recalls.")
        #expect(model.canRetry)
    }

    // MARK: Model matching

    @Test func needsModelPickThenPickShowsRecalls() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(
            decode: [.success(vehicle(model: "F150"))],
            recalls: [
                .success(lookup(.needsModelPick(candidates: ["F-150", "F-150 LIGHTNING"]), model: "F150")),
                .success(lookup(.checked, model: "F-150", recalls: [recall("22V100000")])),
            ])
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN

        await model.lookUp()
        #expect(model.phase == .ready)
        #expect(model.modelCandidates == ["F-150", "F-150 LIGHTNING"])
        #expect(model.recallsNote == "NHTSA lists nothing under F150. These similar names have recalls; pick one only "
            + "if it is this vehicle.")
        #expect(model.recallsCardLine == "Pick a model name to check recalls")

        await model.pickModel("F-150")

        #expect(await provider.recallsCalls == [nil, "F-150"])
        #expect(model.record?.recalls?.status == .checked)
        #expect(model.modelCandidates.isEmpty)
        #expect(model.record?.recalls?.recalls.count == 1)
        #expect(try await rig.savedRecord(run)?.recalls?.queriedModel == "F-150")
    }

    @Test func sortedRecallsPutDoNotDriveFirstThenNewestWithUndatedLastAndTiesStable() async throws {
        func dated(_ number: String, day: Double?, parkIt: Bool = false) -> Recall {
            var r = recall(number)
            r.reportReceivedDate = day.map { Date(timeIntervalSince1970: $0 * 86_400) }
            r.parkIt = parkIt
            return r
        }
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let lookupWithRecalls = lookup(
            .checked,
            recalls: [
                dated("old", day: 100),
                dated("undated-a", day: nil),
                dated("new", day: 300),
                dated("park-old", day: 50, parkIt: true),
                dated("tie-a", day: 200),
                dated("park-undated", day: nil, parkIt: true),
                dated("tie-b", day: 200),
                dated("park-new", day: 400, parkIt: true),
                dated("undated-b", day: nil),
            ])
        let model = VehicleViewModel(
            runID: run, store: rig.store,
            provider: FakeVehicleProvider(decode: [.success(vehicle())], recalls: [.success(lookupWithRecalls)]))
        #expect(model.sortedRecalls.isEmpty)
        model.vinText = validVIN

        await model.lookUp()

        #expect(model.sortedRecalls.map(\.campaignNumber) == [
            "park-new", "park-old", "park-undated", "new", "tie-a", "tie-b", "old", "undated-a", "undated-b",
        ])
        #expect(model.recallsHeader == "Recalls (9) for 2003 HONDA Accord")
    }

    @Test func noMatchShowsNeutralMessageNotZero() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let model = VehicleViewModel(
            runID: run, store: rig.store,
            provider: FakeVehicleProvider(decode: [.success(vehicle())], recalls: [.success(lookup(.noMatch))]))
        model.vinText = validVIN

        await model.lookUp()

        let note = try #require(model.recallsNote)
        #expect(note == "NHTSA lists no recalls for 2003 HONDA Accord. NHTSA gives the same reply for a model "
            + "with no recalls and for a name it does not recognize, so check the VIN at nhtsa.gov/recalls.")
        #expect(!note.contains("0 recalls"))
        #expect(model.recallsHeader == "Recalls for 2003 HONDA Accord")
        #expect(model.recallsCardLine == "NHTSA lists no recalls for 2003 HONDA Accord (same reply as for an unrecognized name); "
            + "check the VIN at nhtsa.gov/recalls")
        #expect(!model.canRetry)
    }

    @Test func checkedZeroFromAnEarlierBuildReadsLikeNoMatch() async throws {
        // Older vehicle.json files may hold `.checked` with no recalls; it is never shown as a confirmed zero.
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        try await rig.store.write(
            try JSONEncoder().encode(
                VehicleRecord(enteredVIN: validVIN, vehicle: vehicle(), recalls: lookup(.checked), updatedAt: Date())),
            .vehicle, run: run)
        let model = VehicleViewModel(runID: run, store: rig.store, provider: FakeVehicleProvider())
        await model.load()
        #expect(model.recallsNote == VehicleViewModel.noRecallsListedNote(lookup(.noMatch)))
        #expect(model.recallsHeader == "Recalls for 2003 HONDA Accord")
        #expect(model.recallsCardLine == "NHTSA lists no recalls for 2003 HONDA Accord (same reply as for an unrecognized name); "
            + "check the VIN at nhtsa.gov/recalls")
    }

    // MARK: VIN checks

    @Test func badChecksumNeedsOverrideAndOverrideLooksUp() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(decode: [.success(vehicle(vin: badChecksumVIN, trusted: false, codes: ["1"]))])
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = badChecksumVIN
        #expect(model.vinCheck == .checksumMismatch)
        #expect(model.showsOverride)
        #expect(model.warning == "This VIN may have a typo. Double-check it, or look it up anyway.")

        // Without the override, nothing is sent; the VIN is still saved.
        await model.lookUp()
        #expect(await provider.decodeCalls.isEmpty)
        #expect(model.phase == .idle)
        #expect(try await rig.savedRecord(run)?.enteredVIN == badChecksumVIN)

        await model.lookUp(overrideCheck: true)
        #expect(await provider.decodeCalls == [badChecksumVIN])
        #expect(model.phase == .ready)
        #expect(model.warning?.contains("NHTSA couldn't confirm this VIN") == true)
    }

    @Test func wrongLengthBelow17SkipsAutoDecodeButSavesVIN() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider()
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = "5UXWX7C5"
        #expect(model.vinCheck == .wrongLength)
        #expect(model.showsOverride)

        await model.lookUp()

        #expect(await provider.decodeCalls.isEmpty)
        #expect(model.phase == .idle)
        #expect(try await rig.savedRecord(run)?.enteredVIN == "5UXWX7C5")
        #expect(try await rig.store.state(for: run).scope?.vehicleId == "5UXWX7C5")
    }

    // MARK: Races

    @Test func doubleTapLooksUpOnlyOnce() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(holdsCalls: true)
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN

        // Two taps in the same main-actor turn: the second sees `.checking` and does nothing.
        // (The suite's time limit turns a regressed guard, where the second tap parks too, into a failure.)
        let first = Task { await model.lookUp() }
        let second = Task { await model.lookUp() }
        await second.value
        #expect(model.phase == .checking)
        #expect(!model.canLookUp)
        // A retry or a model pick during the look-up is ignored too.
        await model.retry()
        await model.pickModel("Accord")

        await provider.waitForCalls(1)
        await provider.release()
        await first.value
        #expect(await provider.decodeCalls.count == 1)
        #expect(await provider.recallsCalls == [nil])
        #expect(model.phase == .ready)
    }

    @Test func cancelledLookUpLeavesRecordAndPhaseSane() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }

        // The view model's work is cancelled while the decode is in flight.
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(decode: [.failure(CancellationError())], holdsCalls: true)
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN
        let task = Task { await model.lookUp() }
        await provider.waitForCalls(1)
        model.cancel()
        await provider.release()
        await task.value
        #expect(model.phase == .idle)
        let saved = try #require(try await rig.savedRecord(run))
        #expect(saved.enteredVIN == validVIN)
        #expect(saved.vehicle == nil)

        // URLError.cancelled during the recalls of a second look-up keeps the earlier decode.
        let run2 = try await rig.makeRun()
        let first = vehicle()
        try await rig.save(
            VehicleRecord(enteredVIN: validVIN, vehicle: first, recalls: lookup(.checked), updatedAt: Date()), run: run2)
        let provider2 = FakeVehicleProvider(
            decode: [.success(first)], recalls: [.failure(URLError(.cancelled))])
        let model2 = VehicleViewModel(runID: run2, store: rig.store, provider: provider2)
        await model2.load()
        await model2.lookUp()
        #expect(model2.phase == .ready)
        let saved2 = try #require(try await rig.savedRecord(run2))
        #expect(saved2.vehicle == first)
        #expect(saved2.recalls == lookup(.checked))

        // A cancelled decode with no error thrown (the provider answered anyway) is not saved either.
        let run3 = try await rig.makeRun()
        let provider3 = FakeVehicleProvider(decode: [.success(vehicle())], holdsCalls: true)
        let model3 = VehicleViewModel(runID: run3, store: rig.store, provider: provider3)
        model3.vinText = validVIN
        let task3 = Task { await model3.lookUp() }
        await provider3.waitForCalls(1)
        model3.cancel()
        await provider3.release()
        await task3.value
        #expect(model3.phase == .idle)
        #expect(try await rig.savedRecord(run3)?.vehicle == nil)
        #expect(await provider3.recallsCalls.isEmpty)
    }

    /// The caller's task (the sheet's button) being cancelled does not stop the look-up.
    @Test func lookUpSurvivesTheCallerBeingCancelled() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(holdsCalls: true)
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN
        let caller = Task { await model.lookUp() }
        await provider.waitForCalls(1)
        caller.cancel()
        await provider.release()
        await caller.value
        await waitUntil { model.phase == .ready }
        #expect(model.phase == .ready)
        #expect(try await rig.savedRecord(run)?.vehicle == vehicle())
    }

    @Test func editingVINAfterDecodeKeepsResultsUntilNewLookUp() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(
            decode: [.success(vehicle()), .success(vehicle(vin: otherValidVIN))],
            recalls: [.success(lookup(.checked, recalls: [recall("1")]))])
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN
        await model.lookUp()
        #expect(model.record?.vehicle?.vin == validVIN)

        // Typing a different VIN keeps the old results until a new look-up starts.
        model.vinText = otherValidVIN
        #expect(model.record?.vehicle?.vin == validVIN)
        #expect(model.record?.recalls?.recalls.count == 1)
        #expect(model.phase == .ready)

        // A new look-up for a different VIN clears them as it starts.
        let gated = FakeVehicleProvider(
            decode: [.success(vehicle(vin: otherValidVIN))], recalls: [.success(lookup(.checked))], holdsCalls: true)
        let model2 = VehicleViewModel(runID: run, store: rig.store, provider: gated)
        await model2.load()
        #expect(model2.record?.vehicle?.vin == validVIN)
        model2.vinText = otherValidVIN
        let task = Task { await model2.lookUp() }
        await gated.waitForCalls(1)
        #expect(model2.record?.vehicle == nil)
        #expect(model2.record?.recalls == nil)
        #expect(model2.record?.enteredVIN == otherValidVIN)
        await gated.release()
        await task.value
        #expect(model2.record?.vehicle?.vin == otherValidVIN)

        // Looking up the SAME VIN again keeps the results while it runs.
        let again = FakeVehicleProvider(
            decode: [.success(vehicle(vin: otherValidVIN))], recalls: [.success(lookup(.checked))], holdsCalls: true)
        let model3 = VehicleViewModel(runID: run, store: rig.store, provider: again)
        await model3.load()
        model3.vinText = otherValidVIN.lowercased()
        let task3 = Task { await model3.lookUp() }
        await again.waitForCalls(1)
        #expect(model3.record?.vehicle?.vin == otherValidVIN)
        await again.release()
        await task3.value
    }

    // MARK: Loading

    @Test func loadsExistingRecordOnOpen() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let record = VehicleRecord(
            enteredVIN: validVIN, vehicle: vehicle(), recalls: lookup(.checked, recalls: [recall("1")]),
            updatedAt: Date(timeIntervalSince1970: 0))
        try await rig.save(record, run: run)
        let provider = FakeVehicleProvider()
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)

        await model.load()

        #expect(model.record == record)
        #expect(model.vinText == validVIN)
        #expect(model.phase == .ready)
        #expect(await provider.decodeCalls.isEmpty)

        // A saved VIN with no decode opens idle, with the VIN in the field.
        let run2 = try await rig.makeRun()
        try await rig.save(VehicleRecord(enteredVIN: "5UXWX7C5", vehicle: nil, recalls: nil, updatedAt: Date()), run: run2)
        let model2 = VehicleViewModel(runID: run2, store: rig.store, provider: provider)
        await model2.load()
        #expect(model2.phase == .idle)
        #expect(model2.vinText == "5UXWX7C5")
    }

    @Test func runWithoutVehicleFileStartsIdle() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider()
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)

        await model.load()

        #expect(model.phase == .idle)
        #expect(model.record == nil)
        #expect(model.vinText.isEmpty)
        #expect(!model.canLookUp)
        #expect(!model.showsOverride)
        #expect(model.warning == nil)
        #expect(model.recallsNote == nil)
        #expect(try await rig.savedRecord(run) == nil)
        #expect(try await rig.store.state(for: run).scope == nil)
        #expect(await provider.decodeCalls.isEmpty)

        // An empty field never writes anything.
        await model.lookUp(overrideCheck: true)
        #expect(try await rig.savedRecord(run) == nil)
        #expect(model.phase == .idle)
    }

    @Test func inputIsNormalisedLive() {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let model = VehicleViewModel(runID: UUID(), store: rig.store, provider: FakeVehicleProvider())
        model.vinText = " 1hg-cm8263\u{2013}3a 004352 "
        #expect(model.vinText == validVIN)
        #expect(model.vinCheck == .valid)
        model.vinText = String(repeating: "A", count: 500)
        #expect(model.vinText.count == 64)
        #expect(model.vinCheck == .wrongLength)
        model.vinText = "1HGCM8263OA004352"
        #expect(model.vinCheck == .badCharacters)
        #expect(model.showsOverride)
    }

    // MARK: Final fix wave

    /// The gate lets a cancelled call go without `release()`, so a cancelled look-up can never hang.
    @Test func cancelledLookUpThenRetryRespectsTheOverrideRule() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }

        // A look-up past the failing check is cancelled mid-decode. The retry may send the VIN: the
        // override was given for it.
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(
            decode: [.success(vehicle(vin: badChecksumVIN, trusted: false, codes: ["1"]))], holdsCalls: true)
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = badChecksumVIN
        let task = Task { await model.lookUp(overrideCheck: true) }
        await provider.waitForCalls(1)
        model.cancel()
        await task.value  // no release(): the cancellation alone lets the gate go
        #expect(model.phase == .idle)
        #expect(try await rig.savedRecord(run)?.vehicle == nil)
        await provider.release()
        await model.retry()
        #expect(await provider.decodeCalls == [badChecksumVIN, badChecksumVIN])
        #expect(model.phase == .ready)

        // The same, but the user then saves the VIN without the override: the retry must not send it.
        let run2 = try await rig.makeRun()
        let provider2 = FakeVehicleProvider(
            decode: [.success(vehicle(vin: badChecksumVIN, trusted: false, codes: ["1"]))], holdsCalls: true)
        let model2 = VehicleViewModel(runID: run2, store: rig.store, provider: provider2)
        model2.vinText = badChecksumVIN
        let task2 = Task { await model2.lookUp(overrideCheck: true) }
        await provider2.waitForCalls(1)
        model2.cancel()
        await task2.value
        await provider2.release()
        await model2.lookUp()
        #expect(model2.phase == .idle)
        await model2.retry()
        #expect(await provider2.decodeCalls == [badChecksumVIN])
        #expect(model2.phase == .idle)
        #expect(try await rig.savedRecord(run2)?.vehicle == nil)
    }

    @Test func decodedVehicleWithoutRecallLookupSaysNotCheckedAndCanRetry() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }

        // A stray URLError.cancelled between the decode commit and the recall save: decode kept, no lookup.
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(
            decode: [.success(vehicle())],
            recalls: [.failure(URLError(.cancelled)), .success(lookup(.checked, recalls: [recall("1")]))])
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN
        await model.lookUp()
        #expect(model.phase == .ready)
        #expect(model.record?.vehicle == vehicle())
        #expect(model.record?.recalls == nil)
        #expect(model.recallsNote == "Recalls not checked yet.")
        #expect(model.recallsCardLine == "Recalls not checked yet")
        #expect(model.recallsHeader == "Recalls")
        #expect(model.canRetry)
        #expect(model.retryTargetsTypedVIN)

        await model.retry()
        #expect(await provider.decodeCalls.count == 1)
        #expect(await provider.recallsCalls == [nil, nil])
        #expect(model.record?.recalls?.recalls.count == 1)
        #expect(!model.canRetry)

        // The same state loaded from disk.
        let run2 = try await rig.makeRun()
        try await rig.save(VehicleRecord(enteredVIN: validVIN, vehicle: vehicle(), recalls: nil, updatedAt: Date()), run: run2)
        let model2 = VehicleViewModel(runID: run2, store: rig.store, provider: FakeVehicleProvider())
        await model2.load()
        #expect(model2.phase == .ready)
        #expect(model2.recallsNote == "Recalls not checked yet.")
        #expect(model2.canRetry)
    }

    @Test func recallsNoteIsQuietWhileTheRecallsAreStillComing() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(holdsCalls: true)
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN
        let task = Task { await model.lookUp() }
        await provider.waitForCalls(1)
        await provider.releaseParked()  // the decode goes; the recalls call parks
        await provider.waitForCalls(2)
        #expect(model.record?.vehicle != nil)
        #expect(model.recallsNote == nil)
        #expect(model.recallsCardLine == nil)
        #expect(!model.canRetry)
        await provider.release()
        await task.value
    }

    @Test func noneOfTheseLooksUpUnderTheDecodedNameNeverAFalseZero() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }

        // Nothing under the vPIC name: .noMatch, not zero.
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(
            decode: [.success(vehicle(model: "F150"))],
            recalls: [
                .success(lookup(.needsModelPick(candidates: ["F-150", "F-150 LIGHTNING"]), model: "F150")),
                .success(lookup(.noMatch, model: "F150")),
            ])
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN
        await model.lookUp()
        #expect(model.decodedModelName == "F150")
        await model.useDecodedModelName()
        #expect(await provider.decodedNameCalls == 1)
        #expect(await provider.recallsCalls == [nil])  // the picker override is never used for it
        #expect(model.record?.recalls?.status == .noMatch)
        #expect(model.modelCandidates.isEmpty)
        #expect(model.recallsNote == "NHTSA lists no recalls for 2003 HONDA F150. NHTSA gives the same reply for a "
            + "model with no recalls and for a name it does not recognize, so check the VIN at nhtsa.gov/recalls.")
        #expect(try await rig.savedRecord(run)?.recalls?.status == .noMatch)

        // Recalls found under the vPIC name: .checked with them.
        let run2 = try await rig.makeRun()
        let provider2 = FakeVehicleProvider(
            decode: [.success(vehicle(model: "F150"))],
            recalls: [
                .success(lookup(.needsModelPick(candidates: ["F-150"]), model: "F150")),
                .success(lookup(.checked, model: "F150", recalls: [recall("22V1")])),
            ])
        let model2 = VehicleViewModel(runID: run2, store: rig.store, provider: provider2)
        model2.vinText = validVIN
        await model2.lookUp()
        await model2.useDecodedModelName()
        #expect(model2.record?.recalls?.status == .checked)
        #expect(model2.record?.recalls?.recalls.count == 1)
    }

    @Test func retryAfterNoneOfTheseRetriesTheDecodedName() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }
        let run = try await rig.makeRun()
        let provider = FakeVehicleProvider(
            decode: [.success(vehicle(model: "F150"))],
            recalls: [
                .success(lookup(.needsModelPick(candidates: ["F-150"]), model: "F150")),
                .success(lookup(.notChecked(reason: "offline"), model: "F150")),
                .success(lookup(.noMatch, model: "F150")),
            ])
        let model = VehicleViewModel(runID: run, store: rig.store, provider: provider)
        model.vinText = validVIN
        await model.lookUp()
        await model.useDecodedModelName()
        #expect(model.canRetry)
        await model.retry()
        #expect(await provider.decodedNameCalls == 2)
        #expect(await provider.recallsCalls == [nil])
        #expect(model.record?.recalls?.status == .noMatch)
    }

    @Test func recallsHeaderAndCardLineNameWhatWasQueried() async throws {
        let rig = VehicleRig()
        defer { rig.cleanUp() }

        // Trusted, recalls found: the header names the queried vehicle; the card line needs no name.
        let run = try await rig.makeRun()
        let model = VehicleViewModel(
            runID: run, store: rig.store,
            provider: FakeVehicleProvider(
                decode: [.success(vehicle())],
                recalls: [.success(lookup(.checked, model: "ACCORD", recalls: [recall("1"), recall("2")]))]))
        model.vinText = validVIN
        await model.lookUp()
        #expect(model.recallsSubject == "2003 HONDA ACCORD")
        #expect(model.recallsHeader == "Recalls (2) for 2003 HONDA ACCORD")
        #expect(model.recallsCardLine == "2 recalls for this model. Check the VIN to see which apply to this car.")

        // Untrusted: both say what was queried, marked unconfirmed.
        let run2 = try await rig.makeRun()
        let model2 = VehicleViewModel(
            runID: run2, store: rig.store,
            provider: FakeVehicleProvider(
                decode: [.success(vehicle(vin: badChecksumVIN, trusted: false, codes: ["1"]))],
                recalls: [.success(lookup(.checked, recalls: [recall("1")]))]))
        model2.vinText = badChecksumVIN
        await model2.lookUp(overrideCheck: true)
        #expect(model2.recallsSubject == "2003 HONDA Accord (unconfirmed)")
        #expect(model2.recallsHeader == "Recalls (1) for 2003 HONDA Accord (unconfirmed)")
        // One bracket only on the card line: no "(unconfirmed) (not VIN-confirmed)".
        #expect(model2.recallsCardLine
            == "1 recall for 2003 HONDA Accord (unconfirmed vehicle). Check the VIN to see if it applies to this car.")

        // Untrusted no match: header and card name what was queried, marked unconfirmed.
        let run3 = try await rig.makeRun()
        let model3 = VehicleViewModel(
            runID: run3, store: rig.store,
            provider: FakeVehicleProvider(
                decode: [.success(vehicle(vin: badChecksumVIN, trusted: false, codes: ["1"]))],
                recalls: [.success(lookup(.noMatch))]))
        model3.vinText = badChecksumVIN
        await model3.lookUp(overrideCheck: true)
        #expect(model3.recallsHeader == "Recalls for 2003 HONDA Accord (unconfirmed)")
        #expect(model3.recallsCardLine ==
            "NHTSA lists no recalls for 2003 HONDA Accord (unconfirmed vehicle; same reply as for an unrecognized name); "
            + "check the VIN at nhtsa.gov/recalls")

        // Trusted, after a model pick: the picked name is shown on the card too.
        let run4 = try await rig.makeRun()
        let model4 = VehicleViewModel(
            runID: run4, store: rig.store,
            provider: FakeVehicleProvider(
                decode: [.success(vehicle(model: "F150"))],
                recalls: [
                    .success(lookup(.needsModelPick(candidates: ["F-150", "F-150 LIGHTNING"]), model: "F150")),
                    .success(lookup(.checked, model: "F-150", recalls: [recall("1")])),
                ]))
        model4.vinText = validVIN
        await model4.lookUp()
        #expect(model4.recallsHeader == "Recalls for 2003 HONDA F150")
        await model4.pickModel("F-150")
        #expect(model4.recallsHeader == "Recalls (1) for 2003 HONDA F-150")
        #expect(model4.recallsCardLine == "1 recall for 2003 HONDA F-150. Check the VIN to see if it applies to this car.")
    }

    // MARK: Wiring

    @Test func vehicleSessionUsesItsOwnShortEphemeralConfiguration() {
        let configuration = AppEnvironment.vehicleSessionConfiguration()
        #expect(configuration.timeoutIntervalForRequest == 15)
        #expect(configuration.timeoutIntervalForResource == 30)
        #expect((configuration.urlCache?.diskCapacity ?? 0) == 0)
        #expect(configuration.timeoutIntervalForRequest != URLSessionTransport.requestTimeout)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vehicle-env-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let environment = AppEnvironment(rootDirectory: folder, infoDictionary: [:])
        #expect(environment.vehicleProvider is NHTSAVehicleProvider)
    }
}
