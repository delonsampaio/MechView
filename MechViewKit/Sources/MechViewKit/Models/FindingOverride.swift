import Foundation

/// An overlay on top of the immutable AI answer in pass1.json; not wired in M1.
///
/// A set field replaces the AI's value for display; any override counts as user-edited.
public struct FindingOverride: Codable, Sendable, Equatable {
    public var findingID: String
    public var severity: Severity?
    public var customerSummary: String?
    public var component: String?

    public init(
        findingID: String,
        severity: Severity? = nil,
        customerSummary: String? = nil,
        component: String? = nil
    ) {
        self.findingID = findingID
        self.severity = severity
        self.customerSummary = customerSummary
        self.component = component
    }
}
