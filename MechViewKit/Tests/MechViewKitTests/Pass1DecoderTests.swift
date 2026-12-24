import Foundation
import Testing
@testable import MechViewKit

@Suite("Pass1Decoder")
struct Pass1DecoderTests {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    private func findingJSON(id: String, severity: String = "red") -> String {
        """
        {
          "id": "\(id)",
          "component": "Front Left Brake Pads",
          "severity": "\(severity)",
          "category": "safety",
          "timestamp_seconds": 14.5,
          "measured_value": "2 mm",
          "dtc_codes": [],
          "tech_transcript": "Pads are low.",
          "customer_summary": "Pads need replacing.",
          "visual_target_hint": "inner brake pad"
        }
        """
    }

    @Test func decodesSpecExample() throws {
        let json = """
        {
          "findings": [
            {
              "id": "string",
              "component": "Front Left Brake Pads",
              "severity": "red",
              "category": "safety",
              "timestamp_seconds": 14.5,
              "measured_value": "2 mm",
              "dtc_codes": ["P0420"],
              "tech_transcript": "Front left pads are down to 2 mil, metal on metal soon.",
              "customer_summary": "Front left brake pads measure 2 mm (below the 3 mm safety threshold) and require immediate replacement to prevent rotor damage.",
              "visual_target_hint": "inner brake pad against the rotor caliper"
            }
          ]
        }
        """
        let result = try Pass1Decoder.decode(data(json))
        #expect(result.findings.count == 1)
        #expect(result.dropped.isEmpty)
        let f = try #require(result.findings.first)
        #expect(f.severity == .red)
        #expect(f.category == .safety)
        #expect(f.component == "Front Left Brake Pads")
        #expect(f.timestampSeconds == 14.5)
        #expect(f.measuredValue == "2 mm")
        #expect(f.dtcCodes == ["P0420"])
        #expect(f.visualTargetHint == "inner brake pad against the rotor caliper")
    }

    @Test func nullMeasuredValueAndMissingDtcCodesDecode() throws {
        let json = """
        {"findings": [{
          "id": "a", "component": "Wipers", "severity": "green", "category": "maintenance",
          "timestamp_seconds": 3, "measured_value": null,
          "tech_transcript": "Wipers fine.", "customer_summary": "Wipers are fine.",
          "visual_target_hint": "wiper blade"
        }]}
        """
        let result = try Pass1Decoder.decode(data(json))
        let f = try #require(result.findings.first)
        #expect(f.measuredValue == nil)
        #expect(f.dtcCodes == [])
    }

    @Test func extraKeysAreIgnored() throws {
        let json = """
        {"extra": true, "findings": [{
          "id": "a", "component": "Wipers", "severity": "green", "category": "maintenance",
          "timestamp_seconds": 3, "unknown_key": 5,
          "tech_transcript": "t", "customer_summary": "c", "visual_target_hint": "h"
        }]}
        """
        let result = try Pass1Decoder.decode(data(json))
        #expect(result.findings.count == 1)
        #expect(result.findings[0].measuredValue == nil)
    }

    @Test func badEnumDropsOnlyThatFinding() throws {
        let json = """
        {"findings": [\(findingJSON(id: "a")), \(findingJSON(id: "b", severity: "orange")), \(findingJSON(id: "c"))]}
        """
        let result = try Pass1Decoder.decode(data(json))
        #expect(result.findings.count == 2)
        #expect(result.findings.map(\.id) == ["a", "c"])
        #expect(result.dropped.count == 1)
        #expect(result.dropped[0].index == 1)
        #expect(!result.dropped[0].reason.isEmpty)
    }

    /// A finding JSON with one line replaced or removed, for lenient/strict decoding checks.
    private func findingJSON(replacing key: String, with line: String?) -> String {
        var lines = findingJSON(id: "ok").split(separator: "\n").map(String.init)
        if let index = lines.firstIndex(where: { $0.contains("\"\(key)\":") }) {
            if let line { lines[index] = line } else { lines.remove(at: index) }
        }
        return lines.joined(separator: "\n")
    }

    @Test(arguments: [
        #""id": null,"#,
        #""id": 7,"#,
        #""id": ["a"],"#,
        nil,   // key missing
    ])
    func missingNullOrNonStringIDDoesNotDropTheFinding(idLine: String?) throws {
        let json = #"{"findings": [\#(findingJSON(replacing: "id", with: idLine)), \#(findingJSON(id: "b"))]}"#
        let result = try Pass1Decoder.decode(data(json))
        #expect(result.dropped.isEmpty)
        #expect(result.findings.map(\.id) == ["", "b"])
        #expect(result.findings[0].component == "Front Left Brake Pads")
    }

    @Test func badCategoryDropsOnlyThatElement() throws {
        let bad = findingJSON(replacing: "category", with: #""category": "cosmetic","#)
        let json = #"{"findings": [\#(findingJSON(id: "a")), \#(bad), \#(findingJSON(id: "c"))]}"#
        let result = try Pass1Decoder.decode(data(json))
        #expect(result.findings.map(\.id) == ["a", "c"])
        #expect(result.dropped.map(\.index) == [1])
    }

    @Test func missingRequiredFieldDropsOnlyThatElement() throws {
        let bad = findingJSON(replacing: "component", with: nil)
        let json = #"{"findings": [\#(findingJSON(id: "a")), \#(bad), \#(findingJSON(id: "c"))]}"#
        let result = try Pass1Decoder.decode(data(json))
        #expect(result.findings.map(\.id) == ["a", "c"])
        #expect(result.dropped.map(\.index) == [1])
    }

    @Test func wrongTypedFieldDropsOnlyThatElement() throws {
        let bad = findingJSON(replacing: "measured_value", with: #""measured_value": 2,"#)
        let json = #"{"findings": [\#(findingJSON(id: "a")), \#(bad), \#(findingJSON(id: "c"))]}"#
        let result = try Pass1Decoder.decode(data(json))
        #expect(result.findings.map(\.id) == ["a", "c"])
        #expect(result.dropped.map(\.index) == [1])
    }

    @Test func nonObjectElementDropsOnlyThatElement() throws {
        let json = #"{"findings": [\#(findingJSON(id: "a")), null, \#(findingJSON(id: "c"))]}"#
        let result = try Pass1Decoder.decode(data(json))
        #expect(result.findings.map(\.id) == ["a", "c"])
        #expect(result.dropped.map(\.index) == [1])
    }

    @Test(arguments: [#""not an object""#, "42", "true", #"["a", "b"]"#, "{}"])
    func anyNonFindingElementIsDroppedAndTheRestKept(element: String) throws {
        let json = #"{"findings": [\#(findingJSON(id: "a")), \#(element), \#(findingJSON(id: "c"))]}"#
        let result = try Pass1Decoder.decode(data(json))
        #expect(result.findings.map(\.id) == ["a", "c"])
        #expect(result.dropped.map(\.index) == [1])
        #expect(!result.dropped[0].reason.isEmpty)
    }

    @Test(arguments: [
        ("timestamp_seconds", #""timestamp_seconds": "14.5","#),
        ("dtc_codes", #""dtc_codes": "P0420","#),
        ("severity", #""severity": 1,"#),
        ("customer_summary", #""customer_summary": ["x"],"#),
    ])
    func otherWrongTypedFieldsDropOnlyThatElement(key: String, line: String) throws {
        let bad = findingJSON(replacing: key, with: line)
        let json = #"{"findings": [\#(findingJSON(id: "a")), \#(bad)]}"#
        let result = try Pass1Decoder.decode(data(json))
        #expect(result.findings.map(\.id) == ["a"], "\(key)")
        #expect(result.dropped.map(\.index) == [1], "\(key)")
    }

    @Test(arguments: ["severity", "category", "timestamp_seconds", "tech_transcript", "customer_summary", "visual_target_hint"])
    func eachMissingRequiredFieldDropsOnlyThatElement(key: String) throws {
        let bad = findingJSON(replacing: key, with: nil)
        let json = #"{"findings": [\#(bad), \#(findingJSON(id: "b"))]}"#
        let result = try Pass1Decoder.decode(data(json))
        #expect(result.findings.map(\.id) == ["b"], "\(key)")
        #expect(result.dropped.map(\.index) == [0], "\(key)")
    }

    @Test func droppedFindingAndDecodingAreEquatableAndCodable() throws {
        let decoding = Pass1Decoding(
            findings: [Finding(
                id: "f1", component: "Wipers", severity: .green, category: .maintenance,
                timestampSeconds: 3, techTranscript: "t", customerSummary: "c", visualTargetHint: "h"
            )],
            dropped: [DroppedFinding(index: 2, reason: "bad")]
        )
        let encoded = try JSONEncoder().encode(decoding)
        #expect(try JSONDecoder().decode(Pass1Decoding.self, from: encoded) == decoding)
        #expect(DroppedFinding(index: 1, reason: "x") != DroppedFinding(index: 2, reason: "x"))
    }

    @Test func findingsRoundTripWithSnakeCaseKeys() throws {
        let findings = [
            Finding(
                id: "f1", component: "Front Left Brake Pads", severity: .red, category: .safety,
                timestampSeconds: 14.5, measuredValue: "2 mm", dtcCodes: ["P0420"],
                techTranscript: "t", customerSummary: "c", visualTargetHint: "h"
            ),
            Finding(
                id: "f2", component: "Wipers", severity: .green, category: .maintenance,
                timestampSeconds: 3, techTranscript: "t2", customerSummary: "c2", visualTargetHint: "h2"
            ),
        ]
        let encoded = try JSONEncoder().encode(findings)
        let json = String(decoding: encoded, as: UTF8.self)
        for key in ["timestamp_seconds", "measured_value", "dtc_codes", "tech_transcript",
                    "customer_summary", "visual_target_hint"] {
            #expect(json.contains("\"\(key)\""), "missing \(key)")
        }
        #expect(try JSONDecoder().decode([Finding].self, from: encoded) == findings)
    }

    @Test func emptyFindingsIsValid() throws {
        let result = try Pass1Decoder.decode(data(#"{"findings": []}"#))
        #expect(result.findings.isEmpty)
        #expect(result.dropped.isEmpty)
    }

    @Test func malformedTopLevelThrows() {
        #expect(throws: (any Error).self) { try Pass1Decoder.decode(data(#"{"nope": 1}"#)) }
        #expect(throws: (any Error).self) { try Pass1Decoder.decode(data("this is not json")) }
    }

    @Test func readsASpokenMileageAndIgnoresAnEmptyOne() throws {
        func miles(_ json: String) throws -> String? { try Pass1Decoder.decode(Data(json.utf8)).odometer }
        #expect(try miles(#"{"findings":[],"odometer":" 88,120 miles "}"#) == "88,120 miles")
        for reply in [#"{"findings":[]}"#, #"{"findings":[],"odometer":null}"#, #"{"findings":[],"odometer":""}"#,
                      #"{"findings":[],"odometer":"unknown"}"#, #"{"findings":[],"odometer":88120}"#] {
            #expect(try miles(reply) == nil, "\(reply)")
        }
    }

    @Test func readsTheDashboardOdometerAndWhenItWasShown() throws {
        let both = try Pass1Decoder.decode(Data(
            #"{"findings":[],"odometer_shown":"88120 mi","odometer_timestamp_seconds":12.5}"#.utf8))
        #expect(both.shownOdometer == "88120 mi")
        #expect(both.odometerSeconds == 12.5)
        for reply in [#"{"findings":[]}"#, #"{"findings":[],"odometer_timestamp_seconds":-1}"#,
                      #"{"findings":[],"odometer_timestamp_seconds":"12"}"#] {
            #expect(try Pass1Decoder.decode(Data(reply.utf8)).odometerSeconds == nil, "\(reply)")
        }
    }
}
