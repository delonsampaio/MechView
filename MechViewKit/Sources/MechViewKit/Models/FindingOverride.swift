import Foundation

/// An overlay on top of the immutable AI answer in pass1.json; the Draft Editor's storage.
///
/// A set field replaces the AI's value for display; any override counts as user-edited.
public struct FindingOverride: Codable, Sendable, Equatable {
    public var findingID: String
    public var severity: Severity?
    public var customerSummary: String?
    public var component: String?

    /// True when the mechanic took the finding off the report.
    public var removed: Bool?
    /// `nil` leaves the AI's value; an empty string clears it.
    public var measuredValue: String?
    /// The square: `nil` leaves the AI's, `[]` removes it, four values set it (`[ymin, xmin, ymax, xmax]`).
    public var squareBox: [Int]?
    /// A different moment of the video for the photo.
    public var frameTimestamp: Double?

    public init(
        findingID: String,
        severity: Severity? = nil,
        customerSummary: String? = nil,
        component: String? = nil,
        removed: Bool? = nil,
        measuredValue: String? = nil,
        squareBox: [Int]? = nil,
        frameTimestamp: Double? = nil
    ) {
        self.findingID = findingID
        self.severity = severity
        self.customerSummary = customerSummary
        self.component = component
        self.removed = removed
        self.measuredValue = measuredValue
        self.squareBox = squareBox
        self.frameTimestamp = frameTimestamp
    }

    /// Changes nothing, so it is not worth keeping.
    public var isEmpty: Bool {
        severity == nil && customerSummary == nil && component == nil && removed != true && measuredValue == nil
            && squareBox == nil && frameTimestamp == nil
    }

    /// What the mechanic changed: a field equal to the AI's (ignoring outer spaces) stays unset.
    public static func make(
        original: Finding, component: String, severity: Severity, customerSummary: String, measuredValue: String
    ) -> FindingOverride {
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func changed(_ text: String, _ old: String) -> String? { trimmed(text) == trimmed(old) ? nil : trimmed(text) }
        return FindingOverride(
            findingID: original.id,
            severity: severity == original.severity ? nil : severity,
            customerSummary: changed(customerSummary, original.customerSummary),
            component: changed(component, original.component),
            measuredValue: changed(measuredValue, original.measuredValue ?? ""))
    }
}
