import Foundation

/// What NHTSA vPIC decoded for a VIN. Every vPIC value is a string and `""` means unknown, so the
/// fields stay strings. `trusted` is true only when the VIN check was `.valid` AND every error code was `"0"`.
public struct VehicleInfo: Codable, Sendable, Equatable {
    public var vin: String
    public var modelYear: String
    public var make: String
    public var model: String
    public var trim: String
    public var bodyClass: String
    public var engine: String
    public var driveType: String
    public var plantCountry: String
    public var errorCodes: [String]
    public var errorText: String
    public var suggestedVIN: String
    public var trusted: Bool
    public var source: String
    public var decodedAt: Date

    public init(
        vin: String, modelYear: String, make: String, model: String, trim: String, bodyClass: String,
        engine: String, driveType: String, plantCountry: String, errorCodes: [String], errorText: String,
        suggestedVIN: String, trusted: Bool, source: String = "NHTSA vPIC", decodedAt: Date
    ) {
        self.vin = vin
        self.modelYear = modelYear
        self.make = make
        self.model = model
        self.trim = trim
        self.bodyClass = bodyClass
        self.engine = engine
        self.driveType = driveType
        self.plantCountry = plantCountry
        self.errorCodes = errorCodes
        self.errorText = errorText
        self.suggestedVIN = suggestedVIN
        self.trusted = trusted
        self.source = source
        self.decodedAt = decodedAt
    }
}

/// One NHTSA recall campaign. Recalls are model-level, not confirmed for a specific vehicle.
public struct Recall: Codable, Sendable, Equatable {
    public var campaignNumber: String
    public var component: String
    public var summary: String
    public var consequence: String
    public var remedy: String
    /// As NHTSA sends it (`DD/MM/YYYY`); kept so the original text is never lost.
    public var reportReceivedDateText: String
    /// `reportReceivedDateText` parsed, or nil when it did not parse.
    public var reportReceivedDate: Date?
    public var manufacturer: String
    public var notes: String?
    public var parkIt: Bool
    public var parkOutSide: Bool
    public var overTheAirUpdate: Bool

    public init(
        campaignNumber: String, component: String, summary: String, consequence: String, remedy: String,
        reportReceivedDateText: String, reportReceivedDate: Date?, manufacturer: String, notes: String?,
        parkIt: Bool, parkOutSide: Bool, overTheAirUpdate: Bool
    ) {
        self.campaignNumber = campaignNumber
        self.component = component
        self.summary = summary
        self.consequence = consequence
        self.remedy = remedy
        self.reportReceivedDateText = reportReceivedDateText
        self.reportReceivedDate = reportReceivedDate
        self.manufacturer = manufacturer
        self.notes = notes
        self.parkIt = parkIt
        self.parkOutSide = parkOutSide
        self.overTheAirUpdate = overTheAirUpdate
    }
}

/// The outcome of a model-level recall lookup, with what was asked so a stale result can be recognised.
public struct RecallLookup: Codable, Sendable, Equatable {
    public enum Status: Codable, Sendable, Equatable {
        /// Recalls found: `recalls` always has at least one entry. NHTSA cannot confirm "zero recalls"
        /// (its empty reply is the same for a model with none and for a name it does not know), so an empty
        /// answer is never `.checked`. (Files from earlier builds may hold a checked zero; read it as `.noMatch`.)
        case checked
        /// NHTSA returned nothing under every name asked (the vPIC name, a picked name, or "None of these"):
        /// none exist, or NHTSA does not recognise the name. Never shown as "0 recalls".
        case noMatch
        /// The lookup failed or was not possible.
        case notChecked(reason: String)
        /// The user must choose one of these recall-catalog model names; each was probed and returned at
        /// least one recall. Never auto-picked, even when there is only one.
        case needsModelPick(candidates: [String])
    }

    public var status: Status
    public var queriedMake: String
    public var queriedModel: String
    public var queriedYear: String
    public var recalls: [Recall]
    public var fetchedAt: Date

    public init(
        status: Status, queriedMake: String, queriedModel: String, queriedYear: String,
        recalls: [Recall], fetchedAt: Date
    ) {
        self.status = status
        self.queriedMake = queriedMake
        self.queriedModel = queriedModel
        self.queriedYear = queriedYear
        self.recalls = recalls
        self.fetchedAt = fetchedAt
    }
}

/// Everything stored in a run's `vehicle.json`: the VIN as entered (saved first, before any network
/// call), the decode if there is one, and the recall lookup if there is one.
///
/// `vehicle.json` is DURABLE (schemaVersion 1): files written by this build must keep decoding in later
/// builds. Its key names and the `RecallLookup.Status` encoding are pinned by exact-string tests in
/// `VehicleModelsTests`; renaming a property or case needs a schemaVersion bump and a migration.
public struct VehicleRecord: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var enteredVIN: String
    public var vehicle: VehicleInfo?
    public var recalls: RecallLookup?
    public var updatedAt: Date

    public init(
        schemaVersion: Int = 1, enteredVIN: String, vehicle: VehicleInfo?, recalls: RecallLookup?, updatedAt: Date
    ) {
        self.schemaVersion = schemaVersion
        self.enteredVIN = enteredVIN
        self.vehicle = vehicle
        self.recalls = recalls
        self.updatedAt = updatedAt
    }
}
