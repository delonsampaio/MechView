import Foundation

/// What the mechanic fills in before sharing. Everything is optional.
public struct ShopHeader: Sendable, Equatable {
    public var shopName: String
    public var technician: String
    public var repairOrder: String
    public var odometer: String

    public init(shopName: String = "", technician: String = "", repairOrder: String = "", odometer: String = "") {
        self.shopName = shopName
        self.technician = technician
        self.repairOrder = repairOrder
        self.odometer = odometer
    }
}

/// A finding as the report shows it, edits applied.
public struct ShopFinding: Sendable, Equatable {
    public var id: String
    public var severity: Severity
    public var component: String
    public var measurement: String?
    public var summary: String
    public var transcript: String
    public var troubleCodes: [String]

    public init(
        id: String, severity: Severity, component: String, measurement: String?, summary: String,
        transcript: String, troubleCodes: [String]
    ) {
        self.id = id
        self.severity = severity
        self.component = component
        self.measurement = measurement
        self.summary = summary
        self.transcript = transcript
        self.troubleCodes = troubleCodes
    }
}

/// The words of the shop copy, in order. Drawing it is the app's job.
public struct ShopDocument: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public let id: String
        public let title: String
        public let lines: [String]
    }

    public struct Section: Sendable, Equatable {
        public let severity: Severity
        public let items: [Item]
    }

    public let disclaimer: String
    public let headerLines: [String]
    public let vehicleLines: [String]
    public let sections: [Section]
    /// Items found fine, one line each, without photos.
    public let goodLines: [String]
    public let recallLines: [String]

    public static func make(
        header: ShopHeader, dateText: String, vehicle: VehicleRecord?, findings: [ShopFinding]
    ) -> ShopDocument {
        let sections = [Severity.red, .yellow].compactMap { severity -> Section? in
            let items = findings.filter { $0.severity == severity }.map(item)
            return items.isEmpty ? nil : Section(severity: severity, items: items)
        }
        return ShopDocument(
            disclaimer: "Internal shop copy. Visual inspection, not an estimate.",
            headerLines: headerLines(header, dateText),
            vehicleLines: vehicleLines(vehicle),
            sections: sections,
            goodLines: findings.filter { $0.severity == .green }.map { "\($0.component): \($0.summary)" },
            recallLines: recallLines(vehicle))
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func headerLines(_ header: ShopHeader, _ dateText: String) -> [String] {
        var lines: [String] = []
        func add(_ prefix: String, _ value: String) {
            if !clean(value).isEmpty { lines.append(prefix + clean(value)) }
        }
        add("Repair order ", header.repairOrder)
        add("Inspected ", dateText)
        add("", header.shopName)
        add("Technician: ", header.technician)
        add("Odometer: ", header.odometer)
        return lines
    }

    private static func vehicleLines(_ record: VehicleRecord?) -> [String] {
        guard let record else { return [] }
        guard let info = record.vehicle else { return ["VIN: \(record.enteredVIN)"] }
        var lines: [String] = []
        if !info.trusted { lines.append("Unconfirmed vehicle: check against the car") }
        let name = [info.modelYear, info.make, info.model, info.trim].map(clean).filter { !$0.isEmpty }
        if !name.isEmpty { lines.append(name.joined(separator: " ")) }
        if !clean(info.engine).isEmpty { lines.append("Engine: \(clean(info.engine))") }
        if !clean(info.driveType).isEmpty { lines.append("Drivetrain: \(clean(info.driveType))") }
        lines.append("VIN: \(info.vin)")
        return lines
    }

    private static func item(_ finding: ShopFinding) -> Item {
        let measurement = clean(finding.measurement ?? "")
        var lines: [String] = []
        if !finding.troubleCodes.isEmpty {
            lines.append("Trouble codes: \(finding.troubleCodes.joined(separator: ", "))")
        }
        lines.append(finding.summary)
        if !clean(finding.transcript).isEmpty {
            lines.append("Technician said: \u{201C}\(clean(finding.transcript))\u{201D}")
        }
        return Item(
            id: finding.id,
            title: measurement.isEmpty ? finding.component : "\(finding.component) \u{00B7} \(measurement)",
            lines: lines)
    }

    /// Never "no recalls": NHTSA listing nothing is not the same as the car having none.
    private static func recallLines(_ record: VehicleRecord?) -> [String] {
        guard record?.vehicle != nil else { return [] }
        let notConfirmed = "Listed for this model year, not confirmed for this vehicle."
        guard let lookup = record?.recalls else { return ["Recalls were not checked."] }
        switch lookup.status {
        case .checked where !lookup.recalls.isEmpty:
            let urgent = lookup.recalls.filter { $0.parkIt || $0.parkOutSide }
            var lines = urgent.map {
                "\($0.parkIt ? "Do Not Drive" : "Park outside"): \($0.component) (campaign \($0.campaignNumber))"
            }
            let others = lookup.recalls.count - urgent.count
            if others > 0 {
                let what = urgent.isEmpty ? "recall" : "other recall"
                lines.append(others == 1 ? "1 \(what) is listed." : "\(others) \(what)s are listed.")
            }
            return lines + [notConfirmed]
        case .checked, .noMatch:
            return ["NHTSA listed no recalls under this model name. Check the VIN at nhtsa.gov/recalls."]
        case .notChecked, .needsModelPick:
            return ["Recalls were not checked."]
        }
    }
}
