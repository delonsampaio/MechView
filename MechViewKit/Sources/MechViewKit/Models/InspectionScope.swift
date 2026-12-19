import Foundation

/// Who and what an inspection belongs to. All nil means "local, single device" (M1).
///
/// An enterprise seam (SPEC section 15): nothing populates or reads it in M1, and a nil scope on
/// `RunState` or `InspectionReport` is not encoded, so today's files are unchanged.
public struct InspectionScope: Codable, Sendable, Equatable {
    public var organizationId: String?
    public var locationId: String?
    public var technicianId: String?
    public var vehicleId: String?
    public var repairOrderNumber: String?

    public init(
        organizationId: String? = nil,
        locationId: String? = nil,
        technicianId: String? = nil,
        vehicleId: String? = nil,
        repairOrderNumber: String? = nil
    ) {
        self.organizationId = organizationId
        self.locationId = locationId
        self.technicianId = technicianId
        self.vehicleId = vehicleId
        self.repairOrderNumber = repairOrderNumber
    }
}
