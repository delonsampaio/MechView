import Foundation

/// NHTSA-backed `VehicleDataProvider`. This file holds the vPIC decode half; recalls arrive in the next task.
public struct NHTSAVehicleProvider: VehicleDataProvider {
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date

    public init(transport: any HTTPTransport, now: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.now = now
    }

    // MARK: Decode

    public func decode(_ vin: VIN, modelYear: String?) async throws -> VehicleInfo {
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

    // MARK: Recalls (stub until the recalls task)

    public func recalls(for vehicle: VehicleInfo, modelOverride: String?) async throws -> RecallLookup {
        RecallLookup(
            status: .notChecked(reason: "not implemented"),
            queriedMake: vehicle.make, queriedModel: modelOverride ?? vehicle.model,
            queriedYear: vehicle.modelYear, recalls: [], fetchedAt: now())
    }

    // MARK: Helpers

    static func decodeRequest(_ vin: VIN, modelYear: String?) throws -> URLRequest {
        var text = "https://vpic.nhtsa.dot.gov/api/vehicles/DecodeVinValues/\(pathSegment(vin.value))?format=json"
        if let modelYear, !modelYear.isEmpty { text += "&modelyear=\(pathSegment(modelYear))" }
        guard let url = URL(string: text) else { throw VehicleLookupError.unreadableReply }
        return URLRequest(url: url)
    }

    /// Percent-encodes everything except ASCII letters and digits, so no input can break out of the path.
    static func pathSegment(_ text: String) -> String {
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

    private struct DecodeEnvelope: Decodable {
        let Results: [[String: FlexibleString]]
    }

    /// vPIC sends strings; null (or an unexpected number/bool) must not fail the whole decode.
    private struct FlexibleString: Decodable {
        let text: String
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                text = ""
            } else if let string = try? container.decode(String.self) {
                text = string.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let number = try? container.decode(Double.self) {
                text = String(number)
            } else if let flag = try? container.decode(Bool.self) {
                text = flag ? "true" : "false"
            } else {
                text = ""
            }
        }
    }
}
