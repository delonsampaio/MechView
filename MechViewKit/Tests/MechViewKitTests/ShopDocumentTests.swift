import Foundation
import Testing
@testable import MechViewKit

struct ShopDocumentTests {
    private func finding(
        _ severity: Severity, _ component: String, measurement: String? = nil, codes: [String] = [],
        transcript: String = "pads are thin"
    ) -> ShopFinding {
        ShopFinding(
            id: component, severity: severity, component: component, measurement: measurement,
            summary: "Summary of \(component)", transcript: transcript, troubleCodes: codes)
    }

    private func vehicle(trusted: Bool = true, recalls: RecallLookup? = nil) -> VehicleRecord {
        VehicleRecord(
            enteredVIN: "1HGCM82633A004352",
            vehicle: VehicleInfo(
                vin: "1HGCM82633A004352", modelYear: "2011", make: "BMW", model: "X3", trim: "xDrive35i",
                bodyClass: "", engine: "3.0L", driveType: "AWD", plantCountry: "", errorCodes: ["0"], errorText: "",
                suggestedVIN: "", trusted: trusted, decodedAt: Date()),
            recalls: recalls, updatedAt: Date())
    }

    private func recall(_ number: String, parkIt: Bool = false) -> Recall {
        Recall(
            campaignNumber: number, component: "FUEL PUMP \(number)", summary: "", consequence: "", remedy: "",
            reportReceivedDateText: "", reportReceivedDate: nil, manufacturer: "", notes: nil,
            parkIt: parkIt, parkOutSide: false, overTheAirUpdate: false)
    }

    private func make(
        _ header: ShopHeader = ShopHeader(), vehicle: VehicleRecord? = nil, findings: [ShopFinding] = []
    ) -> ShopDocument {
        ShopDocument.make(header: header, dateText: "Dec 23, 2026", vehicle: vehicle, findings: findings)
    }

    @Test func headerListsOnlyWhatWasFilledIn() {
        let empty = make()
        #expect(empty.headerLines == ["Inspected Dec 23, 2026"])
        #expect(empty.disclaimer == "Internal shop copy. Visual inspection, not an estimate.")
        let full = make(ShopHeader(
            shopName: " Sam's Garage ", technician: "Sam", repairOrder: "10482", odometer: "88,120"))
        #expect(full.repairOrderLine == "Repair order 10482")
        #expect(full.headerLines == [
            "Inspected Dec 23, 2026", "Sam's Garage", "Technician: Sam", "Odometer: 88,120",
        ])
        #expect(empty.repairOrderLine == nil)
    }

    @Test func vehicleCarriesWhatPartsNeeds() {
        #expect(make().vehicleLines.isEmpty)
        #expect(make(vehicle: vehicle()).vehicleLines == [
            "2011 BMW X3 xDrive35i", "Engine: 3.0L", "Drivetrain: AWD", "VIN: 1HGCM82633A004352",
        ])
        #expect(make(vehicle: vehicle(trusted: false)).vehicleLines.first == "Unconfirmed vehicle: check against the car")
    }

    @Test func urgentAndMonitorAreDetailedAndGoodIsAShortList() {
        let document = make(findings: [
            finding(.green, "Wipers"),
            finding(.yellow, "Battery", transcript: ""),
            finding(.red, "Brakes", measurement: "2 mm", codes: ["C0035", "C0040"]),
        ])
        #expect(document.sections.map(\.severity) == [.red, .yellow])
        #expect(document.sections[0].items[0].title == "URGENT: Brakes \u{00B7} 2 mm")
        #expect(document.sections[1].items[0].title == "MONITOR: Battery")
        #expect(document.sections[0].items[0].spoken == "Technician said: \u{201C}pads are thin\u{201D}")
        #expect(document.sections[1].items[0].spoken == nil)
        #expect(document.sections[0].items[0].lines == ["Trouble codes: C0035, C0040", "Summary of Brakes"])
        #expect(document.sections[1].items[0].lines == ["Summary of Battery"])
        #expect(document.goodLines == ["Wipers: Summary of Wipers"])
    }

    @Test func everyPageNamesTheJob() {
        #expect(make().footer.isEmpty)
        #expect(make(ShopHeader(repairOrder: "10482"), vehicle: vehicle()).footer
            == "RO 10482 \u{00B7} 2011 BMW X3 \u{00B7} VIN \u{2026}3A004352")
    }

    @Test func onlyUrgentRecallsAreSpelledOut() {
        let lookup = RecallLookup(
            status: .checked, queriedMake: "BMW", queriedModel: "X3", queriedYear: "2011",
            recalls: [recall("A1", parkIt: true), recall("B2"), recall("C3")], fetchedAt: Date())
        let document = make(vehicle: vehicle(recalls: lookup))
        #expect(document.recallLines == [
            "Do Not Drive: FUEL PUMP A1 (campaign A1)",
            "2 other recalls are listed.",
            "Listed for this model year, not confirmed for this vehicle.",
        ])
        #expect(make(vehicle: vehicle()).recallLines == ["Recalls were not checked."])
        #expect(make().recallLines.isEmpty)
    }
}
