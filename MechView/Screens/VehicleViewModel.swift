import Foundation
import MechViewKit
import Observation

/// The vehicle of one inspection: the typed VIN, the NHTSA decode and the model-level recalls, kept in
/// the run's `vehicle.json`.
///
/// Every action guards against work already in flight and sets `phase = .checking` synchronously,
/// before its first `await`, so a double tap sends one request. The work runs in a task the view
/// model owns (not the sheet's button), so dismissing the sheet does not stop it; only `cancel()`
/// does, and a cancelled look-up never writes `vehicle.json` or leaves `phase` at `.checking`.
@MainActor @Observable
final class VehicleViewModel {
    enum Phase: Equatable {
        /// Nothing looked up yet (or the VIN was only saved, e.g. a short VIN without the override).
        case idle
        case checking
        /// A decode is on hand. The recalls may still say they were not checked (see `recallsNote`).
        case ready
        /// The decode (or saving the VIN) failed. The VIN is kept; `retry()` tries again.
        case failed(String)
    }

    let runID: UUID
    private(set) var phase: Phase = .idle
    private(set) var record: VehicleRecord?

    /// The VIN field. Normalised as it is set (whitespace and dashes dropped, uppercased, clamped).
    /// Editing it never clears results; a new look-up for a different VIN does.
    var vinText: String {
        get { normalisedVIN }
        set { normalisedVIN = VIN(newValue).value }
    }
    private var normalisedVIN = ""

    @ObservationIgnored private let store: any InspectionStore
    @ObservationIgnored private let provider: any VehicleDataProvider
    @ObservationIgnored private let now: @Sendable () -> Date
    /// The look-up in flight. Owned here so it outlives the caller's task.
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The catalog model name the user picked, reused when the recalls are retried.
    @ObservationIgnored private var pickedModel: String?
    /// The VIN the last look-up tried to save (or the loaded one): what `retry()` works on. Observed,
    /// because `retryTargetsTypedVIN` depends on it.
    private var attemptedVIN: String?
    /// The last look-up was allowed past a failing VIN check. `retry()` never sends a VIN that fails
    /// the check without it.
    @ObservationIgnored private var attemptOverrode = false
    /// Bumped by `load()` and by every action that starts work, so a slow `load()` read that
    /// finishes after a newer action never overwrites that action's result.
    @ObservationIgnored private var generation = 0

    init(
        runID: UUID, store: any InspectionStore, provider: any VehicleDataProvider,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.runID = runID
        self.store = store
        self.provider = provider
        self.now = now
    }

    // MARK: Derived state

    var vinCheck: VIN.Check { VIN(normalisedVIN).check }

    /// Something is typed and nothing is in flight. An invalid VIN can still be "looked up": it is
    /// saved, but only sent to NHTSA through the override.
    var canLookUp: Bool { phase != .checking && !normalisedVIN.isEmpty }

    /// The VIN fails the shape/checksum test, so the "look up anyway" button is offered (no hard block:
    /// old, non-US and short VINs exist).
    var showsOverride: Bool { canLookUp && vinCheck != .valid }

    /// The decoded vehicle belongs to the VIN in the field.
    private var currentVehicle: VehicleInfo? {
        guard let vehicle = record?.vehicle, vehicle.vin == normalisedVIN else { return nil }
        return vehicle
    }

    /// The decode on hand belongs to the VIN in the field and NHTSA could not verify it.
    var isUnverifiedCurrent: Bool { currentVehicle?.trusted == false }

    /// An unverified decode (with NHTSA's own text) first, else a problem with the typed VIN.
    var warning: String? {
        if let vehicle = currentVehicle, !vehicle.trusted {
            let text = vehicle.errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty
                ? "Unverified: NHTSA could not confirm this vehicle from the VIN."
                : "Unverified: NHTSA could not fully decode this VIN. NHTSA says: \(text)"
        }
        guard !normalisedVIN.isEmpty else { return nil }
        switch vinCheck {
        case .valid:
            return nil
        case .checksumMismatch:
            return "The check digit doesn't match. Re-check the VIN, or look it up anyway."
        case .badCharacters:
            return "A VIN uses only letters and digits, never I, O or Q. Re-check it, or look it up anyway."
        case .wrongLength:
            return "A modern VIN has 17 characters; this one has \(normalisedVIN.count). "
                + "Older or non-US vehicles can differ, so look it up anyway if it is right."
        }
    }

    /// What the recall lookup means, in words. `nil` until there is one.
    var recallsNote: String? {
        guard record?.vehicle != nil, let lookup = record?.recalls else { return nil }
        switch lookup.status {
        case .checked where lookup.recalls.isEmpty:
            return "NHTSA lists no recalls for this model year (not confirmed for this specific vehicle). "
                + "Check the VIN at nhtsa.gov/recalls."
        case .checked:
            return "Recalls NHTSA lists for this model year (not confirmed for this specific vehicle). "
                + "Check the VIN at nhtsa.gov/recalls."
        case .noMatch:
            return "NHTSA has no recall records under this model name (this can mean none exist or the name "
                + "differs). Check the VIN at nhtsa.gov/recalls."
        case .notChecked(let reason):
            return "Recalls not checked (\(reason))."
        case .needsModelPick:
            return "Pick the model name NHTSA uses for this vehicle to check its recalls."
        }
    }

    /// The catalog names to choose from when the recalls need a model pick.
    var modelCandidates: [String] {
        guard case .needsModelPick(let candidates)? = record?.recalls?.status else { return [] }
        return candidates
    }

    /// NHTSA's suggested VIN, only when it is a clean 17-character value (no `*` or `!` placeholders)
    /// that differs from the field.
    var suggestedVIN: String? {
        guard let raw = record?.vehicle?.suggestedVIN.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count == 17,
              raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              VIN(raw).value == raw, raw != normalisedVIN
        else { return nil }
        return raw
    }

    /// The VIN in `vehicle.json` (as far as this model knows), `nil` when none is saved.
    var savedVIN: String? { record?.enteredVIN }

    /// The VIN `retry()` would work on: the last one a look-up tried, else the saved one.
    private var retryVIN: String? { attemptedVIN ?? record?.enteredVIN }

    /// `retry()` is for the VIN in the field. When false (the field was edited since), the sheet should
    /// hide or relabel Retry, since it would retry the earlier VIN.
    var retryTargetsTypedVIN: Bool {
        guard let retryVIN else { return false }
        return retryVIN == normalisedVIN
    }

    /// The decode (or saving the VIN) failed, or the recalls were not checked.
    var canRetry: Bool {
        guard phase != .checking else { return false }
        if case .failed = phase { return retryVIN != nil }
        if record?.vehicle != nil, case .notChecked? = record?.recalls?.status { return true }
        return false
    }

    // MARK: Actions

    /// Reads `vehicle.json`. A run without one (every run made before vehicles existed) opens idle.
    /// Any action that starts work (or a newer `load()`) makes an older `load()` drop its read.
    func load() async {
        guard phase != .checking else { return }
        generation += 1
        let mine = generation
        let data = try? await store.read(.vehicle, run: runID)
        // A look-up started (and maybe finished) while reading: its result is newer than this read.
        guard mine == generation, phase != .checking else { return }
        guard let data, let saved = try? JSONDecoder().decode(VehicleRecord.self, from: data) else {
            record = nil
            attemptedVIN = nil
            attemptOverrode = false
            phase = .idle
            return
        }
        record = saved
        normalisedVIN = VIN(saved.enteredVIN).value
        attemptedVIN = normalisedVIN
        attemptOverrode = false
        phase = saved.vehicle != nil ? .ready : .idle
    }

    /// Saves the VIN (and `scope.vehicleId`) first, then decodes and fetches recalls. A VIN that fails
    /// the check is only saved unless `overrideCheck` is set.
    func lookUp(overrideCheck: Bool = false) async {
        guard phase != .checking, !normalisedVIN.isEmpty else { return }
        phase = .checking
        generation += 1
        let vin = VIN(normalisedVIN)
        attemptedVIN = vin.value
        attemptOverrode = overrideCheck
        await perform { model in
            guard await model.saveVIN(vin) else { return }
            model.pickedModel = nil
            await model.decodeIfAllowed(vin, overrode: overrideCheck)
        }
    }

    /// The single retry, for `attemptedVIN` (see `retryTargetsTypedVIN`). Decodes again (after saving
    /// the VIN again) when there is no decode or the last attempt failed, otherwise fetches only the
    /// recalls again. Like `lookUp`, it never sends a VIN that fails the check unless the last look-up
    /// used the override.
    func retry() async {
        guard phase != .checking, let target = retryVIN else { return }
        let lastAttemptFailed = if case .failed = phase { true } else { false }
        let needsDecode = lastAttemptFailed || record?.vehicle == nil
        phase = .checking
        generation += 1
        if needsDecode {
            let vin = VIN(target)
            let overrode = attemptOverrode
            await perform { model in
                // Saved again first: the earlier save may be the thing that failed.
                guard await model.saveVIN(vin) else { return }
                await model.decodeIfAllowed(vin, overrode: overrode)
            }
        } else {
            let model = pickedModel
            await perform { vm in await vm.fetchRecalls(modelOverride: model) }
        }
    }

    /// Fetches the recalls under the catalog model name the user chose.
    func pickModel(_ model: String) async {
        guard phase != .checking, record?.vehicle != nil else { return }
        phase = .checking
        generation += 1
        pickedModel = model
        await perform { vm in await vm.fetchRecalls(modelOverride: model) }
    }

    /// Copies NHTSA's suggested VIN into the field when it is clean (see `suggestedVIN`).
    func useSuggestedVIN() {
        guard let suggestedVIN else { return }
        vinText = suggestedVIN
    }

    /// Stops the look-up in flight. Nothing it had not saved yet is saved.
    func cancel() {
        work?.cancel()
    }

    // MARK: Work

    /// Runs `body` in a task owned by the view model and waits for it. Whatever happens, `phase`
    /// does not stay `.checking`.
    private func perform(_ body: @escaping @MainActor (VehicleViewModel) async -> Void) async {
        let task = Task { @MainActor in
            await body(self)
            if self.phase == .checking { self.settle() }
        }
        work = task
        await task.value
        if work == task { work = nil }
    }

    /// `.ready` with a decode on hand, else `.idle`.
    private func settle() {
        phase = record?.vehicle != nil ? .ready : .idle
    }

    /// Writes the VIN to `vehicle.json` and `scope.vehicleId`. A different VIN starts a fresh record
    /// (the old decode and recalls go); the same VIN keeps them until new results replace them.
    /// The record on screen changes only once `vehicle.json` was written, so a failed write leaves
    /// the previous record on screen, matching the disk.
    private func saveVIN(_ vin: VIN) async -> Bool {
        var updated: VehicleRecord
        if let record, VIN(record.enteredVIN).value == vin.value {
            updated = record
            updated.enteredVIN = vin.value
            updated.updatedAt = now()
        } else {
            updated = VehicleRecord(enteredVIN: vin.value, vehicle: nil, recalls: nil, updatedAt: now())
        }
        do {
            try await write(updated)
            record = updated
            let value = vin.value
            try await store.update(runID) { state in
                var scope = state.scope ?? InspectionScope()
                scope.vehicleId = value
                state.scope = scope
            }
            return true
        } catch {
            phase = .failed("The VIN couldn't be saved. Check the free space and try again.")
            return false
        }
    }

    /// The one gate in front of the network for a VIN: it must pass the check, or come with the override.
    private func decodeIfAllowed(_ vin: VIN, overrode: Bool) async {
        guard vin.check == .valid || overrode else {
            settle()
            return
        }
        await decodeThenRecalls(vin)
    }

    private func decodeThenRecalls(_ vin: VIN) async {
        let vehicle: VehicleInfo
        do {
            vehicle = try await provider.decode(vin, modelYear: nil)
        } catch {
            if Self.isCancellation(error) { return }
            let text = (error as? LocalizedError)?.errorDescription ?? "The vehicle couldn't be looked up."
            phase = .failed("\(text) The VIN is saved; try again.")
            return
        }
        guard var updated = record else { return }
        updated.vehicle = vehicle
        updated.updatedAt = now()
        guard await commit(updated) else { return }
        await fetchRecalls(modelOverride: nil)
    }

    private func fetchRecalls(modelOverride: String?) async {
        guard let vehicle = record?.vehicle else { return }
        let lookup: RecallLookup
        do {
            lookup = try await provider.recalls(for: vehicle, modelOverride: modelOverride)
        } catch {
            if Self.isCancellation(error) { return }
            // The protocol only throws cancellation; anything else still reads as "not checked".
            lookup = RecallLookup(
                status: .notChecked(reason: "lookup failed"), queriedMake: vehicle.make,
                queriedModel: modelOverride ?? vehicle.model, queriedYear: vehicle.modelYear, recalls: [],
                fetchedAt: now())
        }
        guard var updated = record else { return }
        updated.recalls = lookup
        updated.updatedAt = now()
        guard await commit(updated) else { return }
        phase = .ready
    }

    /// Saves and adopts a record, unless the work was cancelled. A failed write leaves the previous
    /// record on screen.
    private func commit(_ updated: VehicleRecord) async -> Bool {
        guard !Task.isCancelled else { return false }
        do {
            try await write(updated)
        } catch {
            phase = .failed("The vehicle couldn't be saved. Check the free space and try again.")
            return false
        }
        record = updated
        return true
    }

    private func write(_ record: VehicleRecord) async throws {
        try await store.write(try JSONEncoder().encode(record), .vehicle, run: runID)
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
