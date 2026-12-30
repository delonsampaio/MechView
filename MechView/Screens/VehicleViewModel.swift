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
    /// How the recalls are asked for, reused when they are retried.
    private enum RecallQuery: Equatable {
        /// Direct under the decoded name first, then probed catalog names (the default after every look-up).
        case automatic
        /// Under a catalog model name the user picked from the offered list.
        case picked(String)
        /// "None of these": under the decoded (vPIC) model name.
        case decodedName
    }
    @ObservationIgnored private var recallQuery: RecallQuery = .automatic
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

    /// The one sentence for a vehicle NHTSA could not confirm (also shown on the details card).
    static let unconfirmedNote = "NHTSA couldn't confirm this VIN. Check these details against the car."

    /// An unconfirmed vehicle (with NHTSA's own text) first, else a problem with the typed VIN.
    var warning: String? {
        if let vehicle = currentVehicle, !vehicle.trusted {
            let text = vehicle.errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? Self.unconfirmedNote : "\(Self.unconfirmedNote) NHTSA says: \(text)"
        }
        guard !normalisedVIN.isEmpty else { return nil }
        switch vinCheck {
        case .valid:
            return nil
        case .checksumMismatch:
            return "This VIN may have a typo. Double-check it, or look it up anyway."
        case .badCharacters:
            return "A VIN uses only letters and digits, never I, O or Q. Re-check it, or look it up anyway."
        case .wrongLength:
            return "A modern VIN has 17 characters; this one has \(normalisedVIN.count). "
                + "Older or non-US vehicles can differ, so look it up anyway if it is right."
        }
    }

    /// What the recall lookup means, in words. `nil` without a decode, and while the recalls are being
    /// fetched for a decode that has none yet. A decode with no lookup saved (e.g. cancelled between
    /// the two saves) says so, never nothing.
    var recallsNote: String? {
        guard record?.vehicle != nil else { return nil }
        guard let lookup = record?.recalls else { return phase == .checking ? nil : "Recalls not checked yet." }
        switch lookup.status {
        case .checked where lookup.recalls.isEmpty, .noMatch:
            // An empty answer (a checked zero only exists in files from earlier builds) is never "0 recalls".
            return Self.noRecallsListedNote(lookup)
        case .checked:
            return "Recalls NHTSA lists for this model year (not confirmed for this specific vehicle). "
                + "Check the VIN at nhtsa.gov/recalls."
        case .notChecked(let reason):
            return "Recalls couldn't be checked (\(reason)). \(VehicleLookupError.nextStep)"
        case .needsModelPick:
            return "NHTSA lists nothing under \(decodedModelName ?? "the decoded model name"). These similar names "
                + "have recalls; pick one only if it is this vehicle."
        }
    }

    /// NHTSA's empty recall reply, in words: it is the same for a model with no recalls and for a name NHTSA
    /// does not recognize, so it is never read as "0 recalls".
    static func noRecallsListedNote(_ lookup: RecallLookup) -> String {
        "NHTSA lists no recalls for \(queriedName(lookup) ?? "this vehicle"). NHTSA gives the same reply for a "
            + "model with no recalls and for a name it does not recognize, so check the VIN at nhtsa.gov/recalls."
    }

    /// "2011 BMW X3" from what the lookup asked for; `nil` when all three are empty.
    private static func queriedName(_ lookup: RecallLookup) -> String? {
        let name = [lookup.queriedYear, lookup.queriedMake, lookup.queriedModel]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return name.isEmpty ? nil : name
    }

    /// What the recall lookup on hand was asked for ("2011 BMW X3"), marked "(unconfirmed)" when
    /// NHTSA could not confirm the vehicle it came from. `nil` without a decode or a lookup.
    var recallsSubject: String? {
        guard let vehicle = record?.vehicle, let lookup = record?.recalls else { return nil }
        let shown = Self.queriedName(lookup) ?? "this vehicle"
        return vehicle.trusted ? shown : "\(shown) (unconfirmed)"
    }

    /// The recalls as the sheet lists them: Do-Not-Drive first, then newest report date first, recalls
    /// without a parsed date last. Ties keep NHTSA's order (the sort is stable).
    var sortedRecalls: [Recall] {
        let recalls = record?.recalls?.recalls ?? []
        return recalls.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element, rhs.element)
            if a.parkIt != b.parkIt { return a.parkIt }
            switch (a.reportReceivedDate, b.reportReceivedDate) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// The sheet's recalls header, naming what was queried. `nil` without a decode.
    var recallsHeader: String? {
        guard record?.vehicle != nil else { return nil }
        guard let lookup = record?.recalls, let subject = recallsSubject else { return "Recalls" }
        switch lookup.status {
        case .checked where !lookup.recalls.isEmpty: return "Recalls (\(lookup.recalls.count)) for \(subject)"
        // A checked zero (earlier builds only) reads like `.noMatch`.
        case .checked, .noMatch, .notChecked, .needsModelPick: return "Recalls for \(subject)"
        }
    }

    /// The one recall line on the report card. It names what was queried when the vehicle is unconfirmed
    /// or the recalls were looked up under another model name than the decoded one (a picked name); it
    /// carries ONE bracket, so an unconfirmed vehicle never reads "(unconfirmed) (not VIN-confirmed)".
    /// `nil` without a decode, and while the first recalls for a decode are being fetched.
    var recallsCardLine: String? {
        guard let vehicle = record?.vehicle else { return nil }
        guard let lookup = record?.recalls else { return phase == .checking ? nil : "Recalls not checked yet" }
        let sameName = lookup.queriedModel.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(vehicle.model.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        let askedFor = Self.queriedName(lookup)
        switch lookup.status {
        case .checked where lookup.recalls.isEmpty, .noMatch:
            // Always names what was asked (a checked zero only exists in files from earlier builds).
            let same = "same reply as for an unrecognized name"
            return "NHTSA lists no recalls for \(askedFor ?? "this vehicle") "
                + "(\(vehicle.trusted ? same : "unconfirmed vehicle; \(same)")); check the VIN at nhtsa.gov/recalls"
        case .checked:
            let count = lookup.recalls.count
            let name = (vehicle.trusted && sameName) ? "this model" : (askedFor ?? "this model")
            let which = count == 1 ? "if it applies" : "which apply"
            let qualifier = vehicle.trusted ? "" : " (unconfirmed vehicle)"
            return "\(count) recall\(count == 1 ? "" : "s") for \(name)\(qualifier). "
                + "Check the VIN to see \(which) to this car."
        case .notChecked(let reason):
            return "Recalls couldn't be checked (\(reason))"
        case .needsModelPick:
            return "Pick a model name to check recalls"
        }
    }

    /// The decoded (vPIC) model name, offered as "None of these: it's a {name}" next to the catalog names.
    var decodedModelName: String? {
        guard let model = record?.vehicle?.model.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty
        else { return nil }
        return model
    }

    /// The catalog names to choose from when the recalls need a model pick (each was probed and has recalls).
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

    /// The decode (or saving the VIN) failed, or the recalls were not checked (including a decode
    /// with no recall lookup saved at all).
    var canRetry: Bool {
        guard phase != .checking else { return false }
        if case .failed = phase { return retryVIN != nil }
        guard record?.vehicle != nil else { return false }
        guard let status = record?.recalls?.status else { return true }
        if case .notChecked = status { return true }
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
        recallQuery = .automatic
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
            model.recallQuery = .automatic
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
            let query = recallQuery
            await perform { vm in await vm.fetchRecalls(query) }
        }
    }

    /// Fetches the recalls under the catalog model name the user chose. Nothing there is `.noMatch`.
    func pickModel(_ model: String) async {
        guard phase != .checking, record?.vehicle != nil else { return }
        phase = .checking
        generation += 1
        recallQuery = .picked(model)
        await perform { vm in await vm.fetchRecalls(.picked(model)) }
    }

    /// "None of these": looks the recalls up under the decoded (vPIC) model name instead of a catalog
    /// name. NHTSA finding nothing there is `.noMatch`, never zero recalls.
    func useDecodedModelName() async {
        guard phase != .checking, decodedModelName != nil else { return }
        phase = .checking
        generation += 1
        recallQuery = .decodedName
        await perform { vm in await vm.fetchRecalls(.decodedName) }
    }

    /// Copies NHTSA's suggested VIN into the field when it is clean (see `suggestedVIN`).
    func useSuggestedVIN() {
        guard let suggestedVIN else { return }
        vinText = suggestedVIN
    }

    /// Drops a half-typed change: the field goes back to the VIN of the car on the report.
    func discardVINEdit() {
        guard let vin = record?.vehicle?.vin else { return }
        vinText = vin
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
            let text = (error as? LocalizedError)?.errorDescription
                ?? "The vehicle couldn't be looked up. Check your connection and try again."
            phase = .failed("\(text) Your VIN is saved.")
            return
        }
        guard var updated = record else { return }
        updated.vehicle = vehicle
        updated.updatedAt = now()
        guard await commit(updated) else { return }
        await fetchRecalls(.automatic)
    }

    private func fetchRecalls(_ query: RecallQuery) async {
        guard let vehicle = record?.vehicle else { return }
        let lookup: RecallLookup
        do {
            switch query {
            case .automatic: lookup = try await provider.recalls(for: vehicle, modelOverride: nil)
            case .picked(let model): lookup = try await provider.recalls(for: vehicle, modelOverride: model)
            case .decodedName: lookup = try await provider.recallsUnderDecodedName(for: vehicle)
            }
        } catch {
            if Self.isCancellation(error) { return }
            // The protocol only throws cancellation; anything else still reads as "not checked".
            let model = if case .picked(let name) = query { name } else { vehicle.model }
            lookup = RecallLookup(
                status: .notChecked(reason: "lookup failed"), queriedMake: vehicle.make,
                queriedModel: model, queriedYear: vehicle.modelYear, recalls: [], fetchedAt: now())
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
