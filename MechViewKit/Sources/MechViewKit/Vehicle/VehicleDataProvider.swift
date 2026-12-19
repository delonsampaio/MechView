import Foundation

/// The M2 seam for vehicle data. `recalls` throws ONLY `CancellationError`: every other failure comes back
/// inside the returned `RecallLookup` (`.notChecked` / `.noMatch`). `decode` throws `VehicleLookupError`
/// (or `CancellationError`).
public protocol VehicleDataProvider: Sendable {
    func decode(_ vin: VIN, modelYear: String?) async throws -> VehicleInfo
    func recalls(for vehicle: VehicleInfo, modelOverride: String?) async throws -> RecallLookup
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

    public var errorDescription: String? {
        switch self {
        case .offline: "NHTSA could not be reached (offline)."
        case .timedOut: "NHTSA took too long to answer."
        case .http(let status): "NHTSA answered with an error (HTTP \(status))."
        case .unreadableReply: "NHTSA's reply could not be read."
        }
    }
}
