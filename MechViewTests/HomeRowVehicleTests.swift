import Foundation
import MechViewKit
import Testing
@testable import MechView

@MainActor
struct HomeRowVehicleTests {
    private func name(for record: VehicleRecord?) async throws -> String? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("row-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FileInspectionStore(root: folder.appendingPathComponent("Inspections"))
        let source = folder.appendingPathComponent("a.mov")
        try Data([1]).write(to: source)
        let run = try await store.createRun(copying: source, durationSeconds: 10)
        if let record {
            try await store.write(try JSONEncoder().encode(record), .vehicle, run: run.id)
        }
        let home = HomeViewModel(
            store: store, pipeline: FixturePipeline(store: store, fixture: .reportMixed),
            configProvider: DefaultRunConfigProvider(), keyProblem: nil)
        await home.refresh()
        return try #require(home.rows.first).vehicleName
    }

    private func info(trusted: Bool, make: String = "BMW") -> VehicleInfo {
        VehicleInfo(
            vin: "1HGCM82633A004352", modelYear: trusted || !make.isEmpty ? "2011" : "", make: make, model: make.isEmpty ? "" : "X3",
            trim: "", bodyClass: "", engine: "", driveType: "", plantCountry: "", errorCodes: ["0"], errorText: "",
            suggestedVIN: "", trusted: trusted, decodedAt: Date())
    }

    private func record(_ vehicle: VehicleInfo?) -> VehicleRecord {
        VehicleRecord(enteredVIN: "1HGCM82633A004352", vehicle: vehicle, recalls: nil, updatedAt: Date())
    }

    @Test func aConfirmedCarIsNamed() async throws {
        #expect(try await name(for: record(info(trusted: true))) == "2011 BMW X3")
    }

    @Test func anUnconfirmedOrUndecodedCarShowsTheEndOfItsVIN() async throws {
        #expect(try await name(for: record(info(trusted: false))) == "VIN \u{2026}004352")
        #expect(try await name(for: record(nil)) == "VIN \u{2026}004352")
    }

    @Test func noVehicleNoName() async throws {
        #expect(try await name(for: nil) == nil)
    }
}
