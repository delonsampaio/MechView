import Foundation

/// NHTSA-backed `VehicleDataProvider`: vPIC decode, and model-level recalls bridged through NHTSA's recall catalog.
public struct NHTSAVehicleProvider: VehicleDataProvider {
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date

    public init(transport: any HTTPTransport, now: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.now = now
    }

    // MARK: Decode

    /// An empty VIN (nothing left after normalising) is refused before any request is built.
    public func decode(_ vin: VIN, modelYear: String?) async throws -> VehicleInfo {
        guard !vin.value.isEmpty else { throw VehicleLookupError.unreadableReply }
        let request = try Self.decodeRequest(vin, modelYear: modelYear)
        let (data, response) = try await send(request)
        guard response.statusCode == 200 else { throw VehicleLookupError.http(response.statusCode) }
        guard let envelope = try? JSONDecoder().decode(DecodeEnvelope.self, from: data),
              let fields = envelope.Results.first
        else { throw VehicleLookupError.unreadableReply }

        func field(_ key: String) -> String { fields[key]?.text ?? "" }
        let year = field("ModelYear"), make = field("Make"), model = field("Model")
        let codes = field("ErrorCode").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let trim = field("Trim").isEmpty ? field("Series") : field("Trim")
        let trusted = vin.check == .valid && codes == ["0"] && !year.isEmpty && !make.isEmpty && !model.isEmpty

        return VehicleInfo(
            vin: vin.value, modelYear: year, make: make, model: model, trim: trim,
            bodyClass: field("BodyClass"),
            engine: Self.engineSummary(
                cylinders: field("EngineCylinders"), displacement: field("DisplacementL"),
                horsepower: field("EngineHP"), fuel: field("FuelTypePrimary")),
            driveType: field("DriveType"), plantCountry: field("PlantCountry"),
            errorCodes: codes, errorText: field("ErrorText"), suggestedVIN: field("SuggestedVIN"),
            trusted: trusted, decodedAt: now())
    }

    // MARK: Recalls

    /// Throws only `CancellationError`; every other failure is returned as `.notChecked` / `.noMatch`.
    ///
    /// `modelOverride` is TRUSTED as a recall-catalog name: it skips the catalog and an empty answer counts as
    /// `.checked` with zero recalls. Callers must only pass a name the user picked from the offered
    /// `.needsModelPick` list, never free text.
    public func recalls(for vehicle: VehicleInfo, modelOverride: String?) async throws -> RecallLookup {
        let year = vehicle.modelYear.trimmingCharacters(in: .whitespacesAndNewlines)
        let make = vehicle.make.trimmingCharacters(in: .whitespacesAndNewlines)
        let override = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        let vPICModel = vehicle.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let lookupModel = override ?? vPICModel

        func result(_ status: RecallLookup.Status, model: String = lookupModel, recalls: [Recall] = []) -> RecallLookup {
            RecallLookup(status: status, queriedMake: make, queriedModel: model, queriedYear: year,
                         recalls: recalls, fetchedAt: now())
        }

        guard !year.isEmpty, !make.isEmpty, !lookupModel.isEmpty else {
            return result(.notChecked(reason: "missing year, make or model"))
        }
        try Task.checkCancellation()

        // The user chose this name from the offered catalog list: treat it like an exact catalog match.
        if let override {
            return try await recallsStep(year: year, make: make, model: override, fromCatalog: true, result)
        }

        let catalog: [String]
        switch try await fetchCatalog(year: year, make: make) {
        case .failure(let reason): return result(.notChecked(reason: reason))
        case .success(let models): catalog = models
        }

        switch ModelMatcher.match(vPICModel, in: catalog) {
        case .exact(let name):
            return try await recallsStep(year: year, make: make, model: name, fromCatalog: true, result)
        case .candidates(let list) where !list.isEmpty:
            return result(.needsModelPick(candidates: list))
        case .candidates, .none:
            return try await recallsStep(year: year, make: make, model: vPICModel, fromCatalog: false, result)
        }
    }

    /// "None of these": recallsByVehicle under the vPIC model name, no catalog step. The name is not a catalog
    /// name, so an empty answer is `.noMatch` (never a checked zero).
    public func recallsUnderDecodedName(for vehicle: VehicleInfo) async throws -> RecallLookup {
        let year = vehicle.modelYear.trimmingCharacters(in: .whitespacesAndNewlines)
        let make = vehicle.make.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = vehicle.model.trimmingCharacters(in: .whitespacesAndNewlines)
        func result(_ status: RecallLookup.Status, model: String = model, recalls: [Recall] = []) -> RecallLookup {
            RecallLookup(status: status, queriedMake: make, queriedModel: model, queriedYear: year,
                         recalls: recalls, fetchedAt: now())
        }
        guard !year.isEmpty, !make.isEmpty, !model.isEmpty else {
            return result(.notChecked(reason: "missing year, make or model"))
        }
        try Task.checkCancellation()
        return try await recallsStep(year: year, make: make, model: model, fromCatalog: false, result)
    }

    /// recallsByVehicle. `fromCatalog` decides what an empty answer means: a catalog name with no records is a
    /// checked zero; the raw vPIC name with no records is only "no match".
    private func recallsStep(
        year: String, make: String, model: String, fromCatalog: Bool,
        _ result: (RecallLookup.Status, String, [Recall]) -> RecallLookup
    ) async throws -> RecallLookup {
        let request = Self.apiRequest(
            path: "/recalls/recallsByVehicle", query: [("make", make), ("model", model), ("modelYear", year)])
        let reply: (Data, HTTPURLResponse)
        do {
            reply = try await send(request)
        } catch let error as VehicleLookupError {
            return result(.notChecked(reason: Self.reason(error)), model, [])
        }
        try Task.checkCancellation()

        let (data, response) = reply
        let envelope = (try? JSONDecoder().decode(Envelope<WireRecall>.self, from: data)).flatMap {
            $0.isComplete ? $0 : nil
        }
        switch (response.statusCode, envelope) {
        case (200, let envelope?) where !envelope.results.isEmpty:
            return result(.checked, model, envelope.results.map(\.recall))
        case (200, let envelope?) where envelope.results.isEmpty,
             (400, let envelope?) where envelope.results.isEmpty:
            return result(fromCatalog ? .checked : .noMatch, model, [])
        case (200, nil), (400, _):
            return result(.notChecked(reason: Self.reason(.unreadableReply)), model, [])
        case (let status, _):
            return result(.notChecked(reason: Self.reason(.http(status))), model, [])
        }
    }

    private enum CatalogOutcome { case success([String]), failure(String) }

    /// products/vehicle/models for year + make (recall issues only). The documented 400 with an empty list
    /// counts as an empty catalog.
    private func fetchCatalog(year: String, make: String) async throws -> CatalogOutcome {
        let request = Self.apiRequest(
            path: "/products/vehicle/models", query: [("modelYear", year), ("make", make), ("issueType", "r")])
        let reply: (Data, HTTPURLResponse)
        do {
            reply = try await send(request)
        } catch let error as VehicleLookupError {
            return .failure(Self.reason(error))
        }
        try Task.checkCancellation()

        let (data, response) = reply
        let envelope = (try? JSONDecoder().decode(Envelope<CatalogEntry.Entry>.self, from: data)).flatMap {
            $0.isComplete ? $0 : nil
        }
        switch (response.statusCode, envelope) {
        case (200, let envelope?):
            return .success(envelope.results.map(\.model.text))
        case (400, let envelope?) where envelope.results.isEmpty:
            return .success([])
        case (200, nil), (400, _):
            return .failure(Self.reason(.unreadableReply))
        case (let status, _):
            return .failure(Self.reason(.http(status)))
        }
    }

    /// Short, URL-free reasons for `.notChecked`.
    static func reason(_ error: VehicleLookupError) -> String {
        switch error {
        case .offline: "offline"
        case .timedOut: "timeout"
        case .http(let status): "NHTSA unavailable (HTTP \(status))"
        case .unreadableReply: "NHTSA reply unreadable"
        }
    }

    /// `DD/MM/YYYY` as NHTSA sends it, read in a fixed Gregorian UTC calendar. Impossible dates are nil.
    static func parseReceivedDate(_ text: String) -> Date? {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 2, parts[1].count == 2, parts[2].count == 4,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let day = Int(parts[0]), let month = Int(parts[1]), let year = Int(parts[2])
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else { return nil }
        return date
    }

    /// An api.nhtsa.gov GET with every query value percent-encoded (only ASCII letters, digits and `-._~` stay),
    /// so `+`, spaces, `&`, `/` and `*` can never change the query's meaning.
    static func apiRequest(path: String, query: [(String, String)]) -> URLRequest {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.nhtsa.gov"
        components.path = path
        components.percentEncodedQuery = query
            .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
        return URLRequest(url: components.url!, timeoutInterval: requestTimeout)
    }

    // MARK: Helpers

    /// Every NHTSA request times out after 15 s (never the Gemini transport's long timeouts).
    static let requestTimeout: TimeInterval = 15

    static func decodeRequest(_ vin: VIN, modelYear: String?) throws -> URLRequest {
        var text = "https://vpic.nhtsa.dot.gov/api/vehicles/DecodeVinValues/\(strictlyEscaped(vin.value))?format=json"
        if let modelYear, !modelYear.isEmpty { text += "&modelyear=\(strictlyEscaped(modelYear))" }
        guard let url = URL(string: text) else { throw VehicleLookupError.unreadableReply }
        return URLRequest(url: url, timeoutInterval: requestTimeout)
    }

    /// Percent-encodes everything except ASCII letters and digits (used for the VIN path segment and the
    /// `modelyear` query value), so no input can break out of its place in the URL.
    static func strictlyEscaped(_ text: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// "6 cyl 3.0 L 300 hp Gasoline", leaving out whatever vPIC left empty.
    static func engineSummary(cylinders: String, displacement: String, horsepower: String, fuel: String) -> String {
        var parts: [String] = []
        if !cylinders.isEmpty { parts.append("\(cylinders) cyl") }
        if !displacement.isEmpty {
            let shown = Double(displacement).map { String(format: "%.1f", $0) } ?? displacement
            parts.append("\(shown) L")
        }
        if !horsepower.isEmpty { parts.append("\(horsepower) hp") }
        if !fuel.isEmpty { parts.append(fuel) }
        return parts.joined(separator: " ")
    }

    /// Sends and maps transport failures. Cancellation is rethrown as `CancellationError`, never mapped.
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            if let urlError = error as? URLError {
                switch urlError.code {
                case .cancelled: throw CancellationError()
                case .timedOut: throw VehicleLookupError.timedOut
                default: throw VehicleLookupError.offline
                }
            }
            throw VehicleLookupError.unreadableReply
        }
    }

    // MARK: Wire shapes

    /// Shared rules for both api.nhtsa.gov envelopes. NHTSA does not paginate these endpoints (we assume the
    /// full list comes back in one reply), so a count larger than the list means the reply is incomplete and is
    /// treated as unreadable rather than silently truncated. A missing count is accepted (the list is taken as
    /// complete); a count that is present but not an integer fails the decode. The documented empty reply is
    /// a decodable empty `results` whose count is 0 or missing, which is exactly `isComplete && isEmpty`.
    private struct Envelope<Item: Decodable>: Decodable {
        let count: Int?
        let results: [Item]
        var isComplete: Bool { (count ?? results.count) <= results.count }

        enum CodingKeys: String, CodingKey { case upper = "Count", lower = "count", results }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            count = try c.decodeIfPresent(Int.self, forKey: .upper) ?? c.decodeIfPresent(Int.self, forKey: .lower)
            results = try c.decode([Item].self, forKey: .results)
        }
    }

    private enum CatalogEntry {
        struct Entry: Decodable {
            let model: FlexibleString
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Key.self)
                model = try c.decodeIfPresent(FlexibleString.self, forKey: .model) ?? FlexibleString(text: "")
            }
            enum Key: String, CodingKey { case model }
        }
    }

    /// One recallsByVehicle result. A non-empty `NHTSACampaignNumber` is required (otherwise the decode fails and
    /// the whole reply is unreadable, so a malformed entry can never become a blank recall or a false zero).
    /// Every other field is optional; booleans may arrive as strings, and older records spell Consequence as
    /// `Conequence`.
    private struct WireRecall: Decodable {
        let recall: Recall

        enum Key: String, CodingKey {
            case NHTSACampaignNumber, Component, Summary, Consequence, Conequence, Remedy, ReportReceivedDate
            case Manufacturer, Notes, parkIt, parkOutSide, overTheAirUpdate
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            func text(_ key: Key) -> String? { ((try? c.decodeIfPresent(FlexibleString.self, forKey: key)) ?? nil)?.text }
            func flag(_ key: Key) -> Bool { ((try? c.decodeIfPresent(FlexibleBool.self, forKey: key)) ?? nil)?.value ?? false }
            guard let campaign = text(.NHTSACampaignNumber)?.nonEmpty else {
                throw DecodingError.keyNotFound(Key.NHTSACampaignNumber, .init(
                    codingPath: c.codingPath, debugDescription: "recall without a campaign number"))
            }
            let consequence = text(.Consequence)?.nonEmpty ?? text(.Conequence) ?? ""
            let dateText = text(.ReportReceivedDate) ?? ""
            let notesNull = (try? c.decodeNil(forKey: .Notes)) ?? true
            recall = Recall(
                campaignNumber: campaign, component: text(.Component) ?? "",
                summary: text(.Summary) ?? "", consequence: consequence, remedy: text(.Remedy) ?? "",
                reportReceivedDateText: dateText,
                reportReceivedDate: NHTSAVehicleProvider.parseReceivedDate(dateText),
                manufacturer: text(.Manufacturer) ?? "", notes: notesNull ? nil : text(.Notes),
                parkIt: flag(.parkIt), parkOutSide: flag(.parkOutSide), overTheAirUpdate: flag(.overTheAirUpdate))
        }
    }

    /// A JSON bool, or a string/number standing in for one ("True", "false", 1, 0). Anything else is false.
    private struct FlexibleBool: Decodable {
        let value: Bool
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let flag = try? container.decode(Bool.self) {
                value = flag
            } else if let string = try? container.decode(String.self) {
                value = ["true", "yes", "1"].contains(string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            } else if let number = try? container.decode(Double.self) {
                value = number != 0
            } else {
                value = false
            }
        }
    }

    private struct DecodeEnvelope: Decodable {
        let Results: [[String: FlexibleString]]
    }

    /// vPIC sends strings; null (or an unexpected number/bool) must not fail the whole decode.
    private struct FlexibleString: Decodable {
        let text: String
        init(text: String) { self.text = text }
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                text = ""
            } else if let string = try? container.decode(String.self) {
                text = string.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let number = try? container.decode(Double.self) {
                // 2011 stays "2011", not "2011.0".
                text = number == number.rounded() && abs(number) < 1e15 ? String(Int64(number)) : String(number)
            } else if let flag = try? container.decode(Bool.self) {
                text = flag ? "true" : "false"
            } else {
                text = ""
            }
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
