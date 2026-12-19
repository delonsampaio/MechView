import Foundation
import Testing
@testable import MechViewKit

// MARK: - Fakes

private enum Step: Sendable {
    case response(Int, Data)
    case failure(URLError.Code)
    case cancelled
}

private actor FakeTransport: HTTPTransport {
    private var script: [Step]
    private(set) var urls: [URL] = []

    init(_ script: [Step]) { self.script = script }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        urls.append(request.url!)
        guard !script.isEmpty else { throw URLError(.cannotConnectToHost) }
        switch script.removeFirst() {
        case .failure(let code): throw URLError(code)
        case .cancelled: throw CancellationError()
        case .response(let status, let body):
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (body, response)
        }
    }

    func upload(_ request: URLRequest, fromFile: URL) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.unsupportedURL)
    }
}

/// Fixtures live next to this file; they are read by path so the package manifest stays untouched.
private func fixture(_ name: String) -> Data {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures/nhtsa/\(name)")
    return try! Data(contentsOf: url)
}

private let sampleDate = Date(timeIntervalSince1970: 1_800_000_000)
private let validVIN = VIN("1HGCM82633A004352")

private func provider(_ script: [Step]) -> (NHTSAVehicleProvider, FakeTransport) {
    let transport = FakeTransport(script)
    return (NHTSAVehicleProvider(transport: transport, now: { sampleDate }), transport)
}

private func json(_ results: String) -> Data {
    Data(#"{"Count":1,"Message":"ok","SearchCriteria":"x","Results":[\#(results)]}"#.utf8)
}

/// A decode body with all the fields a trusted result needs, overridable per key.
private func body(_ overrides: [String: String] = [:]) -> Data {
    var fields = ["ModelYear": "2003", "Make": "HONDA", "Model": "Accord", "ErrorCode": "0"]
    for (key, value) in overrides { fields[key] = value }
    let pairs = fields.map { "\"\($0.key)\":\"\($0.value)\"" }.joined(separator: ",")
    return json("{\(pairs)}")
}

// MARK: - URL

@Test func decodeBuildsTheFlatJSONURL() async throws {
    let (p, transport) = provider([.response(200, body()), .response(200, body())])
    _ = try await p.decode(validVIN)
    _ = try await p.decode(validVIN, modelYear: "2003")
    let urls = await transport.urls.map(\.absoluteString)
    #expect(urls[0] == "https://vpic.nhtsa.dot.gov/api/vehicles/DecodeVinValues/1HGCM82633A004352?format=json")
    #expect(urls[1] == "https://vpic.nhtsa.dot.gov/api/vehicles/DecodeVinValues/1HGCM82633A004352?format=json&modelyear=2003")
}

@Test func vinPathSegmentIsEncodedWithAlphanumericsOnly() async throws {
    let nasty = ["AB/CD", "AB?CD", "AB%CD", "AB CD", "A#B&C=D", ""]
    for raw in nasty {
        let (p, transport) = provider([.response(200, body())])
        // VIN() strips whitespace itself, so the others go through as typed.
        _ = try await p.decode(VIN(raw))
        let url = try #require(await transport.urls.first)
        let comps = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(comps.host == "vpic.nhtsa.dot.gov")
        #expect(comps.queryItems?.count == 1)
        #expect(comps.queryItems?.first?.name == "format")
        let prefix = "/api/vehicles/DecodeVinValues/"
        #expect(comps.percentEncodedPath.hasPrefix(prefix))
        let segment = String(comps.percentEncodedPath.dropFirst(prefix.count))
        #expect(!segment.contains("/"))
        #expect(!segment.contains("?"))
        // Every non-alphanumeric character is percent-escaped (so only letters, digits and "%XX" remain).
        let stripped = segment.replacingOccurrences(of: "%[0-9A-F]{2}", with: "", options: .regularExpression)
        #expect(stripped.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
    }
}

// MARK: - Decoding

@Test func decodesPartialExampleFieldsAsStrings() async throws {
    let (p, transport) = provider([.response(200, fixture("vpic-bmw-x3-partial.json"))])
    let info = try await p.decode(VIN("5UXWX7C5*BA"), modelYear: "2011")
    #expect(info.make == "BMW")
    #expect(info.model == "X3")
    #expect(info.modelYear == "2011")
    #expect(info.trim == "xDrive35i")
    #expect(info.engine == "6 cyl 3.0 L 300 hp Gasoline")
    #expect(info.driveType == "AWD/All-Wheel Drive")
    #expect(info.plantCountry == "GERMANY")
    #expect(info.errorCodes == ["6"])
    #expect(info.errorText == "6 - Incomplete VIN")
    #expect(info.vin == "5UXWX7C5*BA")
    #expect(info.source == "NHTSA vPIC")
    #expect(info.decodedAt == sampleDate)
    #expect(await transport.urls.count == 1)
}

@Test func seriesIsTheTrimFallbackWhenTrimIsEmpty() async throws {
    let (p, _) = provider([.response(200, body(["Trim": "", "Series": "EX-L"]))])
    #expect(try await p.decode(validVIN).trim == "EX-L")
    let (p2, _) = provider([.response(200, body(["Trim": "Sport", "Series": "EX-L"]))])
    #expect(try await p2.decode(validVIN).trim == "Sport")
}

@Test func engineSummaryLeavesOutEmptyParts() async throws {
    let (p, _) = provider([.response(200, body(["EngineCylinders": "4", "FuelTypePrimary": "Gasoline"]))])
    #expect(try await p.decode(validVIN).engine == "4 cyl Gasoline")
    let (p2, _) = provider([.response(200, body())])
    #expect(try await p2.decode(validVIN).engine == "")
}

@Test func nullValuesInResultsDoNotFailDecoding() async throws {
    let data = json(#"{"ModelYear":"2003","Make":"HONDA","Model":null,"Trim":null,"ErrorCode":"0"}"#)
    let (p, _) = provider([.response(200, data)])
    let info = try await p.decode(validVIN)
    #expect(info.model == "")
    #expect(info.trim == "")
    #expect(info.bodyClass == "")  // missing key
    #expect(info.trusted == false)
}

// MARK: - Error codes and trust

@Test func errorCodeSixIsUntrusted() async throws {
    let (p, _) = provider([.response(200, body(["ErrorCode": "6"]))])
    let info = try await p.decode(validVIN)
    #expect(info.errorCodes == ["6"])
    #expect(info.trusted == false)
}

@Test func errorCodesAreTrimmedAndSplit() async throws {
    let (p, _) = provider([.response(200, body(["ErrorCode": "6, 8,11"]))])
    #expect(try await p.decode(validVIN).errorCodes == ["6", "8", "11"])
}

@Test func trustedNeedsValidVINErrorCodeExactlyZeroAndNonEmptyYearMakeModel() async throws {
    // The happy path.
    let (p, _) = provider([.response(200, body())])
    #expect(try await p.decode(validVIN).trusted == true)

    // Surrounding spaces around the 0 still count as exactly "0".
    let (pSpaced, _) = provider([.response(200, body(["ErrorCode": " 0 "]))])
    #expect(try await pSpaced.decode(validVIN).trusted == true)

    // Any other code, even next to a 0, is untrusted.
    let (pTwo, _) = provider([.response(200, body(["ErrorCode": "0,1"]))])
    #expect(try await pTwo.decode(validVIN).trusted == false)

    // Missing/empty code is untrusted.
    let (pEmpty, _) = provider([.response(200, body(["ErrorCode": ""]))])
    #expect(try await pEmpty.decode(validVIN).trusted == false)

    // Each of year, make, model empty is untrusted.
    for key in ["ModelYear", "Make", "Model"] {
        let (pk, _) = provider([.response(200, body([key: ""]))])
        #expect(try await pk.decode(validVIN).trusted == false, "empty \(key)")
    }

    // A bad checksum or wrong length is untrusted even when NHTSA says 0.
    let (pBad, _) = provider([.response(200, body())])
    #expect(try await pBad.decode(VIN("1HGCM82633A004353")).trusted == false)
    let (pShort, _) = provider([.response(200, body())])
    #expect(try await pShort.decode(VIN("12345")).trusted == false)
}

@Test func garbageVINDecodeIsUntrustedWhateverMakeSays() async throws {
    let (p, _) = provider([.response(200, fixture("vpic-garbage-12345.json"))])
    let info = try await p.decode(VIN("12345"))
    #expect(info.make == "SHERMAN + REILLY")
    #expect(info.errorCodes == ["6", "8", "11"])
    #expect(info.trusted == false)

    // Even with a model and year filled in and a perfect VIN, codes other than "0" decide.
    let (p2, _) = provider([.response(200, body(["Make": "SHERMAN + REILLY", "ErrorCode": "6,8,11"]))])
    #expect(try await p2.decode(validVIN).trusted == false)
}

@Test func suggestedVINIsCarried() async throws {
    let (p, _) = provider([.response(200, body(["SuggestedVIN": "1HGCM82633A004352", "ErrorCode": "7"]))])
    let info = try await p.decode(VIN("1HGCM82633A00435"))
    #expect(info.suggestedVIN == "1HGCM82633A004352")
}

// MARK: - Failures

@Test func htmlErrorPageIsUnreadableReply() async throws {
    let html = Data("<html><body>502 Bad Gateway</body></html>".utf8)
    let (p, _) = provider([.response(200, html)])
    await #expect(throws: VehicleLookupError.unreadableReply) { try await p.decode(validVIN) }

    // A JSON reply with no Results is just as unreadable.
    let (p2, _) = provider([.response(200, Data(#"{"Count":0,"Results":[]}"#.utf8))])
    await #expect(throws: VehicleLookupError.unreadableReply) { try await p2.decode(validVIN) }
}

@Test func urlErrorsMapToOfflineOrTimedOut() async throws {
    for code in [URLError.Code.notConnectedToInternet, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed] {
        let (p, _) = provider([.failure(code)])
        await #expect(throws: VehicleLookupError.offline) { try await p.decode(validVIN) }
    }
    let (p, _) = provider([.failure(.timedOut)])
    await #expect(throws: VehicleLookupError.timedOut) { try await p.decode(validVIN) }
}

@Test func cancellationIsRethrownNotMapped() async throws {
    let (p, _) = provider([.cancelled])
    await #expect(throws: CancellationError.self) { try await p.decode(validVIN) }
    let (p2, _) = provider([.failure(.cancelled)])
    await #expect(throws: CancellationError.self) { try await p2.decode(validVIN) }
}

@Test func non200IsHTTPError() async throws {
    for status in [400, 404, 429, 500, 503] {
        let (p, _) = provider([.response(status, body())])
        await #expect(throws: VehicleLookupError.http(status)) { try await p.decode(validVIN) }
    }
}

@Test func lookupErrorsHaveFriendlyDescriptionsWithoutURLs() {
    for error in [VehicleLookupError.offline, .timedOut, .http(503), .unreadableReply] {
        let text = error.errorDescription ?? ""
        #expect(!text.isEmpty)
        #expect(!text.contains("http"))
    }
}
