import Foundation
import Testing
@testable import MechViewKit

/// Task 17: additive enterprise seams. Files written before these fields existed must still decode,
/// and unset fields must not appear in new files.
@Suite struct EnterpriseSeamsTests {
    // A `state.json` as written by the M1 app before the seams (default `.deferredToDate` dates).
    private let legacyState = """
    {
      "createdAt" : 788918400,
      "durationSeconds" : 42.5,
      "failedStage" : "uploading",
      "failureMessage" : "offline",
      "findingCount" : 3,
      "id" : "7B1F0E2A-5C3D-4E8F-9A10-2B3C4D5E6F70",
      "originalFileName" : "walkaround.mov",
      "revision" : 1,
      "schemaVersion" : 1,
      "stage" : "failed",
      "upload" : {
        "isActive" : true,
        "mimeType" : "video\\/mp4",
        "name" : "files\\/abc",
        "uploadedAt" : 788918500,
        "uri" : "https:\\/\\/example.invalid\\/files\\/abc"
      },
      "worstSeverity" : "red"
    }
    """

    // A `report.json` as written by the M1 app before the seams.
    private let legacyReport = """
    {
      "createdAt" : 788918400,
      "findings" : [
        {
          "finding" : {
            "category" : "safety",
            "component" : "Front brake pads",
            "customer_summary" : "Pads are thin.",
            "dtc_codes" : [],
            "id" : "f1",
            "measured_value" : "2 mm",
            "severity" : "red",
            "tech_transcript" : "two mil",
            "timestamp_seconds" : 12.5,
            "visual_target_hint" : "brake pad"
          },
          "hasArrow" : true
        }
      ],
      "modelID" : "gemini-test",
      "runID" : "7B1F0E2A-5C3D-4E8F-9A10-2B3C4D5E6F70",
      "schemaVersion" : 1
    }
    """

    @Test func legacyRunStateStillDecodes() throws {
        let state = try JSONDecoder().decode(RunState.self, from: Data(legacyState.utf8))
        #expect(state.stage == .failed)
        #expect(state.failedStage == .uploading)
        #expect(state.revision == 1)
        #expect(state.scope == nil)
        #expect(state.status == nil)
        #expect(state.updatedAt == nil)
    }

    @Test func legacyReportStillDecodes() throws {
        let report = try JSONDecoder().decode(InspectionReport.self, from: Data(legacyReport.utf8))
        #expect(report.schemaVersion == 1)
        #expect(report.findings.count == 1)
        #expect(report.findings[0].hasArrow)
        #expect(report.findings[0].box2d == nil)
        #expect(report.findings[0].usedTimestamp == nil)
        #expect(report.scope == nil)
    }

    @Test func unsetSeamFieldsAreNotEncoded() throws {
        let state = RunState(id: UUID(), createdAt: Date(timeIntervalSince1970: 0), originalFileName: "a.mov", stage: .saved)
        let stateJSON = try #require(String(data: try JSONEncoder().encode(state), encoding: .utf8))
        for key in ["scope", "status", "updatedAt"] { #expect(!stateJSON.contains("\"\(key)\"")) }

        let finding = Finding(
            id: "f1", component: "c", severity: .red, category: .safety, timestampSeconds: 1,
            techTranscript: "t", customerSummary: "s", visualTargetHint: "h"
        )
        let report = InspectionReport(
            runID: UUID(), createdAt: Date(timeIntervalSince1970: 0), modelID: "m",
            findings: [ReportFinding(finding: finding, hasArrow: false)]
        )
        let reportJSON = try #require(String(data: try JSONEncoder().encode(report), encoding: .utf8))
        for key in ["scope", "box_2d", "box2d", "usedTimestamp"] { #expect(!reportJSON.contains("\"\(key)\"")) }
    }

    @Test func runStateSeamFieldsRoundTrip() throws {
        let scope = InspectionScope(organizationId: "org", locationId: "loc", technicianId: "tech", vehicleId: "veh", repairOrderNumber: "RO-1")
        let state = RunState(
            id: UUID(), createdAt: Date(timeIntervalSince1970: 1), originalFileName: "a.mov", stage: .rendered,
            scope: scope, status: .advisorReview, updatedAt: Date(timeIntervalSince1970: 99)
        )
        let back = try JSONDecoder().decode(RunState.self, from: try JSONEncoder().encode(state))
        #expect(back == state)
        #expect(back.schemaVersion == 1)
    }

    @Test func partialScopeRoundTrips() throws {
        let scope = InspectionScope(organizationId: "org")
        let back = try JSONDecoder().decode(InspectionScope.self, from: try JSONEncoder().encode(scope))
        #expect(back == scope)
        #expect(back.locationId == nil)
        #expect(InspectionScope() == InspectionScope(organizationId: nil))
    }

    @Test func inspectionStatusCasesAndRawValues() throws {
        #expect(InspectionStatus.allCases.map(\.rawValue) ==
            ["draft", "techSubmitted", "advisorReview", "sentToCustomer", "customerResponded", "archived"])
        let back = try JSONDecoder().decode(InspectionStatus.self, from: try JSONEncoder().encode(InspectionStatus.sentToCustomer))
        #expect(back == .sentToCustomer)
    }

    @Test func reportSeamFieldsRoundTrip() throws {
        let finding = Finding(
            id: "f1", component: "c", severity: .red, category: .safety, timestampSeconds: 1,
            techTranscript: "t", customerSummary: "s", visualTargetHint: "h"
        )
        let report = InspectionReport(
            runID: UUID(), createdAt: Date(timeIntervalSince1970: 0), modelID: "m",
            findings: [ReportFinding(finding: finding, hasArrow: true, box2d: [10, 20, 300, 400], usedTimestamp: 12.5)],
            scope: InspectionScope(vehicleId: "veh")
        )
        let back = try JSONDecoder().decode(InspectionReport.self, from: try JSONEncoder().encode(report))
        #expect(back.findings == report.findings)
        #expect(back.scope == report.scope)
        // The key matches Pass2Result, pass2/<id>.json and Annotation.
        let json = try #require(String(data: try JSONEncoder().encode(report), encoding: .utf8))
        #expect(json.contains("\"box_2d\":[10,20,300,400]"))
        #expect(!json.contains("\"box2d\""))
    }

    // MARK: make

    private func finding(_ id: String, _ severity: Severity = .red) -> Finding {
        Finding(
            id: id, component: "c\(id)", severity: severity, category: .safety, timestampSeconds: 1,
            techTranscript: "t", customerSummary: "s", visualTargetHint: "h"
        )
    }

    @Test func makeCopiesBoxAndTimestampFromOutcome() throws {
        let box = try #require(NormalizedBox(array: [100, 200, 300, 400]))
        let report = InspectionReport.make(
            runID: UUID(), createdAt: Date(timeIntervalSince1970: 0), modelID: "m",
            findings: [finding("f1"), finding("f2", .yellow), finding("f3", .green), finding("f4", .green)],
            outcomes: [
                Pass2Outcome(findingID: "f1", box: box, usedTimestamp: 9.5),
                Pass2Outcome(findingID: "f2", box: nil, usedTimestamp: 4),
                Pass2Outcome(findingID: "f3", box: nil, usedTimestamp: 5, errorMessage: "boom"),
            ]
        )
        let byID = Dictionary(uniqueKeysWithValues: report.findings.map { ($0.finding.id, $0) })
        #expect(byID["f1"]?.hasArrow == true)
        #expect(byID["f1"]?.box2d == [100, 200, 300, 400])
        #expect(byID["f1"]?.usedTimestamp == 9.5)
        #expect(byID["f2"]?.hasArrow == false)
        #expect(byID["f2"]?.box2d == nil)
        #expect(byID["f2"]?.usedTimestamp == 4)
        #expect(byID["f3"]?.hasArrow == false)
        #expect(byID["f3"]?.usedTimestamp == 5)
        // No outcome at all: still reported, nothing to copy.
        #expect(byID["f4"]?.hasArrow == false)
        #expect(byID["f4"]?.box2d == nil)
        #expect(byID["f4"]?.usedTimestamp == nil)
    }

    // MARK: Annotation and FindingOverride

    @Test func annotationRoundTripsWithAllFields() throws {
        let annotation = Annotation(
            findingID: "f1", box2d: [10, 20, 30, 40],
            arrowTail: NormalizedPoint(y: 5, x: 6), arrowTip: NormalizedPoint(y: 7, x: 8),
            label: "Pad", isUserEdited: true
        )
        let data = try JSONEncoder().encode(annotation)
        #expect(try JSONDecoder().decode(Annotation.self, from: data) == annotation)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains("\"arrowTail\":[5,6]"))
    }

    @Test func annotationDefaultsAndMinimalRoundTrip() throws {
        let annotation = Annotation(findingID: "f2", box2d: [1, 2, 3, 4])
        #expect(annotation.isUserEdited == false)
        let back = try JSONDecoder().decode(Annotation.self, from: try JSONEncoder().encode(annotation))
        #expect(back == annotation)
        #expect(back.arrowTail == nil && back.arrowTip == nil && back.label == nil)
        // isUserEdited may be absent in stored data.
        let bare = try JSONDecoder().decode(Annotation.self, from: Data(#"{"findingID":"f3","box_2d":[1,2,3,4]}"#.utf8))
        #expect(bare.isUserEdited == false)
    }

    @Test func normalizedPointRejectsWrongArity() {
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(NormalizedPoint.self, from: Data("[1,2,3]".utf8)) }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(NormalizedPoint.self, from: Data("[1]".utf8)) }
    }

    @Test func findingOverrideRoundTrips() throws {
        let full = FindingOverride(findingID: "f1", severity: .yellow, customerSummary: "Edited", component: "Rear pads")
        #expect(try JSONDecoder().decode(FindingOverride.self, from: try JSONEncoder().encode(full)) == full)
        let sparse = FindingOverride(findingID: "f2", severity: .green)
        let back = try JSONDecoder().decode(FindingOverride.self, from: try JSONEncoder().encode(sparse))
        #expect(back == sparse)
        #expect(back.customerSummary == nil && back.component == nil)
    }
}
