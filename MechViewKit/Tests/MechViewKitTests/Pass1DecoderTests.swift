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

    @Test func emptyFindingsIsValid() throws {
        let result = try Pass1Decoder.decode(data(#"{"findings": []}"#))
        #expect(result.findings.isEmpty)
        #expect(result.dropped.isEmpty)
    }

    @Test func malformedTopLevelThrows() {
        #expect(throws: (any Error).self) { try Pass1Decoder.decode(data(#"{"nope": 1}"#)) }
        #expect(throws: (any Error).self) { try Pass1Decoder.decode(data("this is not json")) }
    }
}
