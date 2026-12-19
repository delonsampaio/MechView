import Foundation

/// The business lifecycle of an inspection (SPEC section 15). Independent of `RunStage`, which only
/// tracks the processing pipeline. A nil `RunState.status` means `draft`; nothing stamps or reads it in M1.
public enum InspectionStatus: String, Codable, Sendable, Equatable, CaseIterable {
    case draft, techSubmitted, advisorReview, sentToCustomer, customerResponded, archived
}
