import MechViewKit
import SwiftUI

/// One place for how a severity looks. The colours come from `AnnotatedImageRenderer`, so a
/// card's band and the arrow drawn on its frame always match.
extension Severity {
    var color: Color {
        let c = AnnotatedImageRenderer.rgb(for: self)
        return Color(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
    }

    /// Text colour that stays readable on `color`.
    var onColor: Color {
        self == .yellow ? .black : .white
    }

    var label: String {
        switch self {
        case .red: "Urgent"
        case .yellow: "Monitor"
        case .green: "Good"
        }
    }

    /// A shape as well as a colour, so the meaning does not rest on colour alone.
    var systemImage: String {
        switch self {
        case .red: "exclamationmark.octagon.fill"
        case .yellow: "exclamationmark.triangle.fill"
        case .green: "checkmark.circle.fill"
        }
    }
}
