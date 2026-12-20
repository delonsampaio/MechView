import Foundation
import Testing
@testable import MechViewKit

// MARK: - Fakes

private enum Step: Sendable {
    case response(Int, Data)
    case failure(URLError.Code)
    case cancelled
    /// Cancels the calling task, then answers (so the provider's own cancellation checks are what stop it).
    case cancelTaskThenRespond(Int, Data)
}

private actor FakeTransport: HTTPTransport {
    private var script: [Step]
    private(set) var urls: [URL] = []
    private(set) var timeouts: [TimeInterval] = []

    init(_ script: [Step]) { self.script = script }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        urls.append(request.url!)
        timeouts.append(request.timeoutInterval)
        guard !script.isEmpty else { throw URLError(.cannotConnectToHost) }
        switch script.removeFirst() {
        case .failure(let code): throw URLError(code)
        case .cancelled: throw CancellationError()
        case .cancelTaskThenRespond(let status, let body):
            withUnsafeCurrentTask { $0?.cancel() }
            return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!)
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
    // (An empty VIN never reaches the URL: see emptyOrWhitespaceVINSendsNoRequest.)
    let nasty = ["AB/CD", "AB?CD", "AB%CD", "AB CD", "A#B&C=D"]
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

@Test func emptyOrWhitespaceVINSendsNoRequest() async throws {
    for raw in ["", "   ", " - \n\t", "\u{200B}\u{FEFF}"] {
        let (p, transport) = provider([.response(200, body())])
        await #expect(throws: VehicleLookupError.unreadableReply) { try await p.decode(VIN(raw)) }
        await #expect(throws: VehicleLookupError.unreadableReply) { try await p.decode(VIN(raw), modelYear: "2003") }
        #expect(await transport.urls.isEmpty)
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
    #expect(info.errorText.hasPrefix("6 - Incomplete VIN; 8 - No detailed data available currently; 11 - Incorrect Model Year"))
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
    let next = "Check your connection and try again, or check nhtsa.gov/recalls."
    let expected: [(VehicleLookupError, String)] = [
        (.offline, "No internet connection. \(next)"),
        (.timedOut, "NHTSA didn't respond in time. \(next)"),
        (.http(503), "NHTSA is unavailable. \(next)"),
        (.unreadableReply, "Couldn't read NHTSA's reply. \(next)"),
    ]
    for (error, text) in expected {
        #expect(error.errorDescription == text)
        #expect(!text.lowercased().contains("http"))
        #expect(!text.contains("503"))
    }
}

// MARK: - Recalls

private func vehicle(year: String = "2011", make: String = "BMW", model: String = "X3", trusted: Bool = true) -> VehicleInfo {
    VehicleInfo(
        vin: "5UXWX7C5*BA", modelYear: year, make: make, model: model, trim: "", bodyClass: "", engine: "",
        driveType: "", plantCountry: "", errorCodes: trusted ? ["0"] : ["6"], errorText: "", suggestedVIN: "",
        trusted: trusted, decodedAt: sampleDate)
}

private let teslaModelY = vehicle(year: "2023", make: "TESLA", model: "Model Y")

private func catalog(_ models: [String]) -> Data {
    let entries = models.map { #"{"modelYear":"2011","make":"BMW","model":"\#($0)"}"# }.joined(separator: ",")
    return Data(#"{"count":\#(models.count),"message":"Results returned successfully","results":[\#(entries)]}"#.utf8)
}

private let emptyRecalls200 = Data(#"{"Count":0,"Message":"Results returned successfully","results":[]}"#.utf8)
private let empty400 = Step.response(400, fixture("recalls-nomatch-400.json"))

private func recallsURL(_ make: String, _ model: String, _ year: String) -> String {
    "https://api.nhtsa.gov/recalls/recallsByVehicle?make=\(make)&model=\(model)&modelYear=\(year)"
}

private func catalogURL(_ make: String, _ year: String) -> String {
    "https://api.nhtsa.gov/products/vehicle/models?modelYear=\(year)&make=\(make)&issueType=r"
}

private func isNotChecked(_ status: RecallLookup.Status) -> Bool {
    if case .notChecked = status { return true }
    return false
}

// MARK: Direct first

@Test func teslaModelYDirectHitIsCheckedWithOneRequest() async throws {
    // Real capture: recallsByVehicle under the plain vPIC name "Model Y" has 17 recalls; no catalog call.
    let (p, transport) = provider([.response(200, fixture("recalls-tesla-model-y-2023.json"))])
    let lookup = try await p.recalls(for: teslaModelY)
    #expect(await transport.urls.map(\.absoluteString) == [recallsURL("TESLA", "Model%20Y", "2023")])
    #expect(lookup.status == .checked)
    #expect(lookup.recalls.count == 17)
    #expect(lookup.queriedModel == "Model Y")
    #expect(lookup.queriedMake == "TESLA")
    #expect(lookup.queriedYear == "2023")
    #expect(lookup.fetchedAt == sampleDate)
}

@Test func directCallSendsTheVPICSpelling() async throws {
    let (p, transport) = provider([.response(200, fixture("recalls-bmw-x3-2011.json"))])
    let lookup = try await p.recalls(for: vehicle(model: " x3 "))
    #expect(await transport.urls.map(\.absoluteString) == [recallsURL("BMW", "x3", "2011")])
    #expect(lookup.status == .checked)
    #expect(lookup.recalls.count == 4)
    #expect(lookup.queriedModel == "x3")
}

@Test func teslaLookAlikesThatAllComeBackEmptyAreNoMatch() async throws {
    // Real captures: the direct name is 400-empty here (scripted), and all four catalog look-alikes answer
    // 400-empty: never a picker of dead names, never a checked zero.
    let (p, transport) = provider([
        empty400, .response(200, fixture("models-tesla-2023.json")), empty400, empty400, empty400, empty400,
    ])
    let lookup = try await p.recalls(for: teslaModelY)
    #expect(lookup.status == .noMatch)
    #expect(lookup.recalls.isEmpty)
    #expect(lookup.queriedModel == "Model Y")
    #expect(await transport.urls.map(\.absoluteString) == [
        recallsURL("TESLA", "Model%20Y", "2023"),
        catalogURL("TESLA", "2023"),
        recallsURL("TESLA", "MODEL%20Y%20%28All%20Variants%29", "2023"),
        recallsURL("TESLA", "MODEL%20Y%20RWD%20EARLY%20RELEASE", "2023"),
        recallsURL("TESLA", "MODEL%20Y%20RWD%20LATER%20RELEASE", "2023"),
        recallsURL("TESLA", "MODEL%20Y%20%28ALL%20VARIANTS%29%20LATER%20RELEASE", "2023"),
    ])
}

@Test func probedLookAlikesWithRecallsAreTheOnlyPickerNames() async throws {
    // "328": direct empty; catalog look-alikes 328I (empty) and 328I XDRIVE (recalls), most similar first.
    let (p, transport) = provider([
        empty400, .response(200, fixture("models-bmw-2011.json")),
        empty400, .response(200, fixture("recalls-bmw-x3-2011.json")),
    ])
    let lookup = try await p.recalls(for: vehicle(model: "328"))
    #expect(lookup.status == .needsModelPick(candidates: ["328I XDRIVE"]))  // one is still never auto-picked
    #expect(lookup.recalls.isEmpty)
    #expect(lookup.queriedModel == "328")
    #expect(await transport.urls.map(\.absoluteString) == [
        recallsURL("BMW", "328", "2011"), catalogURL("BMW", "2011"),
        recallsURL("BMW", "328I", "2011"), recallsURL("BMW", "328I%20XDRIVE", "2011"),
    ])

    // Both with recalls: both offered, most similar first.
    let (p2, _) = provider([
        empty400, .response(200, fixture("models-bmw-2011.json")),
        .response(200, fixture("recalls-legacy-conequence.json")), .response(200, fixture("recalls-bmw-x3-2011.json")),
    ])
    #expect(try await p2.recalls(for: vehicle(model: "328")).status == .needsModelPick(candidates: ["328I", "328I XDRIVE"]))
}

@Test func probesAreCappedAtSix() async throws {
    let names = ["X3 A", "X3 B", "X3 C", "X3 D", "X3 E", "X3 F", "X3 G", "X3 H"]
    let (p, transport) = provider([empty400, .response(200, catalog(names))] + Array(repeating: empty400, count: 8))
    let lookup = try await p.recalls(for: vehicle())
    #expect(lookup.status == .noMatch)
    let urls = await transport.urls.map(\.absoluteString)
    #expect(urls.count == 2 + NHTSAVehicleProvider.maxProbes)
    #expect(NHTSAVehicleProvider.maxProbes == 6)
    #expect(urls.last == recallsURL("BMW", "X3%20F", "2011"))
}

@Test func sameNameTriesAndLookAlikeProbesShareTheCapOfSix() async throws {
    // 2 fold-equal spellings + 6 look-alikes: exactly 6 extra requests (2 same-name tries, then 4 probes).
    let names = ["X-3", "X 3", "X3 A", "X3 B", "X3 C", "X3 D", "X3 E", "X3 F"]
    let (p, transport) = provider([empty400, .response(200, catalog(names))] + Array(repeating: empty400, count: 8))
    #expect(try await p.recalls(for: vehicle()).status == .noMatch)
    let urls = await transport.urls.map(\.absoluteString)
    #expect(urls.count == 2 + 6)
    #expect(Array(urls.dropFirst(2)) == [
        recallsURL("BMW", "X-3", "2011"), recallsURL("BMW", "X%203", "2011"), recallsURL("BMW", "X3%20A", "2011"),
        recallsURL("BMW", "X3%20B", "2011"), recallsURL("BMW", "X3%20C", "2011"), recallsURL("BMW", "X3%20D", "2011"),
    ])
}

@Test func foldEqualCatalogNameIsTriedAutomatically() async throws {
    let (p, transport) = provider([
        empty400, .response(200, catalog(["F150 RAPTOR", "F150"])), .response(200, fixture("recalls-bmw-x3-2011.json")),
    ])
    let lookup = try await p.recalls(for: vehicle(year: "2011", make: "FORD", model: "F-150"))
    #expect(lookup.status == .checked)
    #expect(lookup.recalls.count == 4)
    #expect(lookup.queriedModel == "F150")
    #expect(await transport.urls.map(\.absoluteString) == [
        recallsURL("FORD", "F-150", "2011"), catalogURL("FORD", "2011"), recallsURL("FORD", "F150", "2011"),
    ])

    // A case-only difference is not sent again (NHTSA is case-insensitive).
    let (p2, transport2) = provider([empty400, .response(200, catalog(["X3"]))])
    #expect(try await p2.recalls(for: vehicle()).status == .noMatch)
    #expect(await transport2.urls.count == 2)
}

@Test func foldEqualNameEmptyFallsThroughToLookAlikes() async throws {
    let (p, transport) = provider([
        empty400, .response(200, catalog(["F150", "F150 RAPTOR"])),
        empty400, .response(200, fixture("recalls-bmw-x3-2011.json")),
    ])
    let lookup = try await p.recalls(for: vehicle(make: "FORD", model: "F-150"))
    #expect(lookup.status == .needsModelPick(candidates: ["F150 RAPTOR"]))
    #expect(await transport.urls.count == 4)
}

@Test func hondaAccordWithNoRecallsIsNoMatchNeverZero() async throws {
    // recallsByVehicle answers a real model with no recalls exactly like an unknown name: 400 + empty.
    let accord = vehicle(year: "2026", make: "HONDA", model: "Accord")
    let (p, transport) = provider([empty400, .response(200, catalog(["ACCORD", "CIVIC"]))])
    let lookup = try await p.recalls(for: accord)
    #expect(lookup.status == .noMatch)
    #expect(lookup.recalls.isEmpty)
    #expect(await transport.urls.count == 2)

    // A 200 with an empty list is the same "no match".
    let (p2, _) = provider([.response(200, emptyRecalls200), .response(200, catalog([]))])
    #expect(try await p2.recalls(for: accord).status == .noMatch)
}

@Test func catalogFailureAfterACleanEmptyDirectCallIsNoMatch() async throws {
    let html = Data("<html><body>502 Bad Gateway</body></html>".utf8)
    let shortCatalog = Data(#"{"count":5,"message":"ok","results":[{"modelYear":"2011","make":"BMW","model":"X3 A"}]}"#.utf8)
    for catalogStep in [Step.failure(.notConnectedToInternet), .failure(.timedOut), .response(503, Data()),
                        .response(200, html), .response(400, html), .response(200, shortCatalog)] {
        let (p, transport) = provider([empty400, catalogStep])
        let lookup = try await p.recalls(for: vehicle())
        #expect(lookup.status == .noMatch)
        #expect(await transport.urls.count == 2)  // a truncated catalog is never used for probes
    }
    // The catalog's own documented 400-empty reply is an empty catalog: no probes, no match.
    let (p, transport) = provider([
        empty400, .response(400, Data(#"{"count":0,"message":"Results returned successfully","results":[]}"#.utf8)),
    ])
    #expect(try await p.recalls(for: vehicle()).status == .noMatch)
    #expect(await transport.urls.count == 2)
}

@Test func failedProbeStopsProbingAndIsNotCheckedUnlessSomethingWasFound() async throws {
    let catalogNames = ["X3 A", "X3 B", "X3 C"]
    // Nothing found before the failure: the lookup is incomplete, so "not checked" (Retry), not "no match".
    let (p, transport) = provider([empty400, .response(200, catalog(catalogNames)), empty400, .failure(.timedOut)])
    #expect(try await p.recalls(for: vehicle()).status == .notChecked(reason: "NHTSA didn't respond in time"))
    #expect(await transport.urls.count == 4)

    // Found before the failure: what was found is offered.
    let (p2, transport2) = provider([
        empty400, .response(200, catalog(catalogNames)),
        .response(200, fixture("recalls-bmw-x3-2011.json")), .response(500, Data()),
    ])
    #expect(try await p2.recalls(for: vehicle()).status == .needsModelPick(candidates: ["X3 A"]))
    #expect(await transport2.urls.count == 4)

    // A failing fold-equal try is "not checked" too.
    let (p3, _) = provider([empty400, .response(200, catalog(["X-3"])), .failure(.notConnectedToInternet)])
    #expect(try await p3.recalls(for: vehicle()).status == .notChecked(reason: "no internet"))
}

@Test func plusAndSpacesInNamesArePercentEncoded() async throws {
    let (p, transport) = provider([empty400, .response(200, catalog([]))])
    _ = try await p.recalls(for: vehicle(make: "SHERMAN + REILLY", model: "X3 xDrive/35i&a=b*"))
    let urls = await transport.urls.map(\.absoluteString)
    #expect(urls == [
        "https://api.nhtsa.gov/recalls/recallsByVehicle?make=SHERMAN%20%2B%20REILLY&model=X3%20xDrive%2F35i%26a%3Db%2A&modelYear=2011",
        "https://api.nhtsa.gov/products/vehicle/models?modelYear=2011&make=SHERMAN%20%2B%20REILLY&issueType=r",
    ])
}

@Test func parsesRecallFieldsAndBoolTypes() async throws {
    let (p, _) = provider([.response(200, fixture("recalls-bmw-x3-2011.json"))])
    let lookup = try await p.recalls(for: vehicle())
    let first = try #require(lookup.recalls.first)
    #expect(first.campaignNumber == "17V683000")
    #expect(first.component == "ENGINE AND ENGINE COOLING:EXHAUST SYSTEM:EMISSION CONTROL:CRANKCASE (PCV)")
    #expect(first.summary.hasPrefix("BMW of North America, LLC (BMW) is recalling certain 2008-2011 128i"))
    #expect(first.consequence.hasPrefix("An electrical short can cause the parts within the PCV valve to melt"))
    #expect(first.remedy.hasPrefix("BMW will notify owners"))
    #expect(first.manufacturer == "BMW of North America, LLC")
    #expect(first.notes?.hasPrefix("Owners may also contact") == true)
    #expect(first.reportReceivedDateText == "30/10/2017")
    #expect(first.parkIt == false)
    #expect(first.parkOutSide == false)
    #expect(first.overTheAirUpdate == false)
    #expect(lookup.recalls.map(\.campaignNumber) == ["17V683000", "16V333000", "11V341000", "23V707000"])
}

@Test func boolFieldsGivenAsStringsAreAccepted() async throws {
    let (p, _) = provider([.response(200, fixture("recalls-bool-strings.json"))])
    let lookup = try await p.recalls(for: vehicle())
    #expect(lookup.status == .checked)
    let recall = try #require(lookup.recalls.first)
    #expect(recall.parkIt == true)
    #expect(recall.parkOutSide == false)
    #expect(recall.overTheAirUpdate == false)
}

@Test func decodesLegacyConequenceKey() async throws {
    let (p, _) = provider([.response(200, fixture("recalls-legacy-conequence.json"))])
    let lookup = try await p.recalls(for: vehicle())
    let recall = try #require(lookup.recalls.first)
    #expect(recall.consequence.hasPrefix("An electrical short can cause the parts within the PCV valve to melt"))
}

@Test func overrideIsOneCallAndEmptyIsNoMatch() async throws {
    // The override came from the offered list, so it goes straight to recallsByVehicle, no catalog.
    let (p, transport) = provider([empty400])
    let lookup = try await p.recalls(for: vehicle(model: "328"), modelOverride: "328I XDRIVE")
    #expect(lookup.status == .noMatch)
    #expect(lookup.recalls.isEmpty)
    #expect(lookup.queriedModel == "328I XDRIVE")
    #expect(await transport.urls.map(\.absoluteString) == [recallsURL("BMW", "328I%20XDRIVE", "2011")])

    let (p1, _) = provider([.response(200, emptyRecalls200)])
    #expect(try await p1.recalls(for: vehicle(model: "328"), modelOverride: "328I").status == .noMatch)

    let (p2, _) = provider([.response(200, fixture("recalls-bmw-x3-2011.json"))])
    let lookup2 = try await p2.recalls(for: vehicle(model: "X3 xDrive"), modelOverride: " X3 ")
    #expect(lookup2.status == .checked)
    #expect(lookup2.recalls.count == 4)
    #expect(lookup2.queriedModel == "X3")

    let (p3, _) = provider([.failure(.notConnectedToInternet)])
    #expect(try await p3.recalls(for: vehicle(), modelOverride: "X3").status == .notChecked(reason: "no internet"))
}

@Test func offlineOnTheDirectCallIsNotCheckedWithNoCatalogRequest() async throws {
    let (p, transport) = provider([.failure(.notConnectedToInternet)])
    let lookup = try await p.recalls(for: vehicle())
    #expect(lookup.status == .notChecked(reason: "no internet"))
    #expect(lookup.recalls.isEmpty)
    #expect(await transport.urls.count == 1)

    let (p2, transport2) = provider([.failure(.timedOut)])
    #expect(try await p2.recalls(for: vehicle()).status == .notChecked(reason: "NHTSA didn't respond in time"))
    #expect(await transport2.urls.count == 1)

    for status in [404, 429, 500, 503] {
        let (p3, transport3) = provider([.response(status, Data())])
        #expect(try await p3.recalls(for: vehicle()).status == .notChecked(reason: "NHTSA is unavailable"))
        #expect(await transport3.urls.count == 1)
    }
}

@Test func htmlOrMalformedDirectReplyIsNotCheckedWithNoCatalogRequest() async throws {
    let html = Data("<html><body>502 Bad Gateway</body></html>".utf8)
    for step in [Step.response(200, html), .response(400, html), .response(400, Data(#"{"message":"bad request"}"#.utf8))] {
        let (p, transport) = provider([step])
        #expect(try await p.recalls(for: vehicle()).status == .notChecked(reason: "couldn't read NHTSA's reply"))
        #expect(await transport.urls.count == 1)
    }
}

@Test func emptyMakeOrYearIsNotChecked() async throws {
    for v in [vehicle(year: ""), vehicle(make: " "), vehicle(model: "")] {
        let (p, transport) = provider([])
        let lookup = try await p.recalls(for: v)
        #expect(lookup.status == .notChecked(reason: "missing year, make or model"))
        #expect(await transport.urls.isEmpty)
    }
    // An override fills in a missing model.
    let (p, _) = provider([.response(200, fixture("recalls-bmw-x3-2011.json"))])
    #expect(try await p.recalls(for: vehicle(model: ""), modelOverride: "X3").status == .checked)
}

@Test func untrustedVehicleStillLooksUpWhenYearMakeModelPresent() async throws {
    let (p, transport) = provider([.response(200, fixture("recalls-bmw-x3-2011.json"))])
    let lookup = try await p.recalls(for: vehicle(trusted: false))
    #expect(lookup.status == .checked)
    #expect(await transport.urls.count == 1)
}

@Test func receivedDateParsesDDMMYYYYAndKeepsText() async throws {
    let (p, _) = provider([.response(200, fixture("recalls-bmw-x3-2011.json"))])
    let lookup = try await p.recalls(for: vehicle())
    let first = try #require(lookup.recalls.first)
    #expect(first.reportReceivedDateText == "30/10/2017")
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let expected = utc.date(from: DateComponents(year: 2017, month: 10, day: 30))
    #expect(first.reportReceivedDate == expected)
    #expect(lookup.recalls[1].reportReceivedDate == utc.date(from: DateComponents(year: 2016, month: 5, day: 23)))

    // Bad dates stay nil but keep their text.
    for text in ["", "2017-10-30", "31/02/2017", "10/30/2017", "aa/bb/cccc", "30/10/17x"] {
        #expect(NHTSAVehicleProvider.parseReceivedDate(text) == nil, "\(text)")
    }
}

@Test func cancellationIsThrownNotMappedToNotChecked() async throws {
    // A transport that reports cancellation, on the direct call, the catalog and a probe.
    let (p, _) = provider([.cancelled])
    await #expect(throws: CancellationError.self) { try await p.recalls(for: vehicle()) }
    let (p1, _) = provider([empty400, .failure(.cancelled)])
    await #expect(throws: CancellationError.self) { try await p1.recalls(for: vehicle()) }
    let (p2, _) = provider([empty400, .response(200, catalog(["X3 A"])), .failure(.cancelled)])
    await #expect(throws: CancellationError.self) { try await p2.recalls(for: vehicle()) }

    // A cancelled task, even when the transport would have answered.
    let (p3, transport3) = provider([.response(200, fixture("recalls-bmw-x3-2011.json"))])
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await p3.recalls(for: vehicle())
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(await transport3.urls.isEmpty)
}

@Test func cancellationBetweenProbesThrowsAndSendsNoMoreProbes() async throws {
    // The task is cancelled while the first probe is answered (a clean empty that would otherwise go on).
    let (p, transport) = provider([
        empty400, .response(200, fixture("models-tesla-2023.json")),
        .cancelTaskThenRespond(400, fixture("recalls-nomatch-400.json")), empty400, empty400, empty400,
    ])
    let task = Task { try await p.recalls(for: teslaModelY) }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(await transport.urls.count == 3)
}

@Test func cancellationBeforeTheNextProbeSendsNothingMore() async throws {
    // Cancelled while the same-name try is answered: the first look-alike probe is never sent.
    let (p, transport) = provider([
        empty400, .response(200, catalog(["X-3", "X3 A"])),
        .cancelTaskThenRespond(400, fixture("recalls-nomatch-400.json")), empty400,
    ])
    let task = Task { try await p.recalls(for: vehicle()) }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(await transport.urls.count == 3)

    // Cancelled while the catalog is answered: no probe at all.
    let (p2, transport2) = provider([
        empty400, .cancelTaskThenRespond(200, fixture("models-tesla-2023.json")), empty400,
    ])
    let task2 = Task { try await p2.recalls(for: teslaModelY) }
    await #expect(throws: CancellationError.self) { try await task2.value }
    #expect(await transport2.urls.count == 2)
}

// MARK: - Fix round 1

@Test func everyNHTSARequestHasA15SecondTimeout() async throws {
    let (p, transport) = provider([.response(200, body())])
    _ = try await p.decode(validVIN)
    let (p2, transport2) = provider([empty400, .response(200, catalog(["X3 A"])), empty400])
    _ = try await p2.recalls(for: vehicle())
    #expect(await transport.timeouts == [15])
    #expect(await transport2.timeouts == [15, 15, 15])
}

@Test func unicodeMakeAndModelAreUTF8PercentEncoded() async throws {
    let (p, transport) = provider([empty400, .response(200, catalog([]))])
    _ = try await p.recalls(for: vehicle(make: "CITROËN", model: "Ü 3 🚗"))
    let urls = await transport.urls.map(\.absoluteString)
    #expect(urls == [
        "https://api.nhtsa.gov/recalls/recallsByVehicle?make=CITRO%C3%8BN&model=%C3%9C%203%20%F0%9F%9A%97&modelYear=2011",
        "https://api.nhtsa.gov/products/vehicle/models?modelYear=2011&make=CITRO%C3%8BN&issueType=r",
    ])
}

@Test func numericVPICValuesRenderWithoutAFraction() async throws {
    let data = json(#"{"ModelYear":2011,"Make":"BMW","Model":"X3","DisplacementL":3.5,"ErrorCode":0}"#)
    let (p, _) = provider([.response(200, data)])
    let info = try await p.decode(validVIN)
    #expect(info.modelYear == "2011")
    #expect(info.errorCodes == ["0"])
    #expect(info.engine == "3.5 L")
}

@Test func recallWithoutCampaignNumberMakesTheReplyUnreadable() async throws {
    let bodies = [
        #"{"Count":1,"Message":"ok","results":[{}]}"#,
        #"{"Count":1,"Message":"ok","results":[{"nhtsaCampaignNumber":"17V683000","summary":"x"}]}"#,
        #"{"Count":2,"Message":"ok","results":[{"NHTSACampaignNumber":"17V683000"},{"NHTSACampaignNumber":"  "}]}"#,
    ]
    for text in bodies {
        // Never silently dropped into a false zero or a blank recall: on the direct call, an override, and a probe.
        let (p, _) = provider([.response(200, Data(text.utf8))])
        let lookup = try await p.recalls(for: vehicle())
        #expect(lookup.status == .notChecked(reason: "couldn't read NHTSA's reply"), "\(text)")
        #expect(lookup.recalls.isEmpty)
        let (p1, _) = provider([.response(200, Data(text.utf8))])
        #expect(try await p1.recalls(for: vehicle(), modelOverride: "X3").status == .notChecked(reason: "couldn't read NHTSA's reply"))
        let (p2, _) = provider([empty400, .response(200, catalog(["X3 A"])), .response(200, Data(text.utf8))])
        #expect(try await p2.recalls(for: vehicle()).status == .notChecked(reason: "couldn't read NHTSA's reply"))
    }
    // The real reply still decodes.
    let (p, _) = provider([.response(200, fixture("recalls-bmw-x3-2011.json"))])
    #expect(try await p.recalls(for: vehicle()).recalls.count == 4)
}

@Test func countLargerThanResultsIsNotCheckedNeverTruncated() async throws {
    let one = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/nhtsa/recalls-legacy-conequence.json"), encoding: .utf8)
        .replacingOccurrences(of: #""Count":\s*1"#, with: #""Count":7"#, options: .regularExpression)
    #expect(one.contains(#""Count":7"#))
    let (p, transport) = provider([.response(200, Data(one.utf8))])
    #expect(try await p.recalls(for: vehicle()).status == .notChecked(reason: "couldn't read NHTSA's reply"))
    #expect(await transport.urls.count == 1)

    // A count that matches is fine.
    let (p3, _) = provider([.response(200, fixture("recalls-bmw-x3-2011.json"))])
    #expect(try await p3.recalls(for: vehicle()).status == .checked)
}

@Test func emptyFourHundredRulesMatchInBothSteps() async throws {
    // Decodable empty results with Count 0 or no Count at all: the documented empty reply, in both steps.
    for countPart in [#""Count":0,"count":0,"#, ""] {
        let empty = Data("{\(countPart)\"results\":[]}".utf8)
        let (p, transport) = provider([.response(400, empty), .response(400, empty)])
        #expect(try await p.recalls(for: vehicle()).status == .noMatch, "\(countPart)")
        #expect(await transport.urls.count == 2)
    }
    // A non-zero count with empty results, or no results key, is unreadable: on the direct call that is
    // "not checked"; as a catalog reply after a clean empty direct call it is "no match" with no probes.
    for bad in [#"{"Count":3,"count":3,"results":[]}"#, #"{"Count":0,"count":0}"#] {
        let (pRecalls, tRecalls) = provider([.response(400, Data(bad.utf8))])
        #expect(try await pRecalls.recalls(for: vehicle()).status == .notChecked(reason: "couldn't read NHTSA's reply"), "\(bad)")
        #expect(await tRecalls.urls.count == 1)
        let (pCatalog, tCatalog) = provider([empty400, .response(400, Data(bad.utf8))])
        #expect(try await pCatalog.recalls(for: vehicle()).status == .noMatch, "\(bad)")
        #expect(await tCatalog.urls.count == 2)
    }
}

// MARK: - "None of these": the decoded (vPIC) name, looked up directly

@Test func decodedNameLookupSkipsTheCatalogAndUsesTheVPICName() async throws {
    let (p, transport) = provider([.response(200, fixture("recalls-bmw-x3-2011.json"))])
    let lookup = try await p.recallsUnderDecodedName(for: vehicle(model: " X3 xDrive "))
    #expect(await transport.urls.map(\.absoluteString) ==
        ["https://api.nhtsa.gov/recalls/recallsByVehicle?make=BMW&model=X3%20xDrive&modelYear=2011"])
    #expect(lookup.status == .checked)
    #expect(lookup.recalls.count == 4)
    #expect(lookup.queriedModel == "X3 xDrive")
    #expect(lookup.queriedMake == "BMW")
    #expect(lookup.queriedYear == "2011")
}

@Test func decodedNameLookupNeverReportsAFalseZero() async throws {
    // The documented 400 + empty list is "no match", never "0 recalls".
    let (p, _) = provider([empty400])
    let lookup = try await p.recallsUnderDecodedName(for: vehicle(model: "X3 xDrive"))
    #expect(lookup.status == .noMatch)
    #expect(lookup.recalls.isEmpty)

    // A 200 with an empty list is the same "no match".
    let (p2, _) = provider([.response(200, emptyRecalls200)])
    #expect(try await p2.recallsUnderDecodedName(for: vehicle()).status == .noMatch)

    // Offline is "not checked"; missing fields send nothing.
    let (p3, _) = provider([.failure(.notConnectedToInternet)])
    #expect(try await p3.recallsUnderDecodedName(for: vehicle()).status == .notChecked(reason: "no internet"))
    let (p4, transport4) = provider([])
    #expect(isNotChecked(try await p4.recallsUnderDecodedName(for: vehicle(model: "  ")).status))
    #expect(await transport4.urls.isEmpty)

    // Cancellation is thrown, not mapped.
    let (p5, _) = provider([.cancelled])
    await #expect(throws: CancellationError.self) { try await p5.recallsUnderDecodedName(for: vehicle()) }
}
