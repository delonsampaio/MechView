import Foundation

/// The M2 seam for vehicle data. `recalls` and `recallsUnderDecodedName` throw ONLY `CancellationError`: every
/// other failure comes back inside the returned `RecallLookup` (`.notChecked` / `.noMatch`). `decode` throws
/// `VehicleLookupError` (or `CancellationError`); an empty VIN is refused before any request.
public protocol VehicleDataProvider: Sendable {
    func decode(_ vin: VIN, modelYear: String?) async throws -> VehicleInfo
    /// Direct first under the decoded (vPIC) name; only when that is empty are recall-catalog look-alikes probed
    /// and the ones with recalls offered as `.needsModelPick`. `modelOverride` is only ever a name the user
    /// picked from that list. `.checked` always carries at least one recall; an empty answer is `.noMatch`.
    func recalls(for vehicle: VehicleInfo, modelOverride: String?) async throws -> RecallLookup
    /// "None of these": the recalls under the decoded (vPIC) model name, skipping the catalog. An empty answer
    /// is `.noMatch`, never a checked zero.
    func recallsUnderDecodedName(for vehicle: VehicleInfo) async throws -> RecallLookup
}

extension VehicleDataProvider {
    public func decode(_ vin: VIN) async throws -> VehicleInfo {
        try await decode(vin, modelYear: nil)
    }

    public func recalls(for vehicle: VehicleInfo) async throws -> RecallLookup {
        try await recalls(for: vehicle, modelOverride: nil)
    }
}

/// Why a vehicle lookup failed. Carries no URL, so the VIN cannot leak through an error message.
public enum VehicleLookupError: Error, Equatable, LocalizedError {
    case offline
    case timedOut
    case http(Int)
    case unreadableReply

    /// Plain words for the reason, then the next step. Never contains a URL, a status code or the VIN.
    public var errorDescription: String? {
        let reason: String
        switch self {
        case .offline: reason = "No internet connection"
        case .timedOut: reason = "NHTSA didn't respond in time"
        case .http: reason = "NHTSA is unavailable"
        case .unreadableReply: reason = "Couldn't read NHTSA's reply"
        }
        return "\(reason). \(Self.nextStep)"
    }

    /// What to do about any NHTSA failure.
    public static let nextStep = "Check your connection and try again, or check nhtsa.gov/recalls."
}
