import MechViewKit
import SwiftUI
import UIKit

/// An sRGB colour as plain bytes, so the contrast rules below can be tested without UIKit.
struct SRGB: Equatable, Sendable {
    let r: UInt8
    let g: UInt8
    let b: UInt8

    init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    static let white = SRGB(0xFF, 0xFF, 0xFF)
    static let black = SRGB(0x00, 0x00, 0x00)

    var color: Color { Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255) }
    fileprivate var uiColor: UIColor { UIColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) }

    /// `self` drawn at `alpha` over `background`.
    func blended(_ alpha: Double, over background: SRGB) -> SRGB {
        func mix(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Double(a) * alpha + Double(b) * (1 - alpha)).rounded()) }
        return SRGB(mix(r, background.r), mix(g, background.g), mix(b, background.b))
    }

    /// WCAG 2 contrast ratio between two colours.
    func contrast(with other: SRGB) -> Double {
        func luminance(_ c: SRGB) -> Double {
            func linear(_ v: UInt8) -> Double {
                let s = Double(v) / 255
                return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
        }
        let a = luminance(self), b = luminance(other)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Picks the colour for the current appearance.
    static func adaptive(light: SRGB, dark: SRGB) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? dark.uiColor : light.uiColor })
    }
}

/// One place for how a severity looks on screen. The arrows baked into frames keep the colours in
/// `AnnotatedImageRenderer.rgb` (SPEC section 9); the UI uses a darker red so white text on it
/// reaches WCAG AA (4.5:1), while green and yellow already do.
extension Severity {
    /// The fill behind text (card bands, count tiles) and the colour of severity icons.
    var fillRGB: SRGB {
        switch self {
        case .red: SRGB(0xC6, 0x28, 0x28)
        case .yellow: SRGB(0xF9, 0xA8, 0x25)
        case .green: SRGB(0x2E, 0x7D, 0x32)
        }
    }

    var color: Color { fillRGB.color }

    /// Text colour that stays readable on `fillRGB`.
    var onRGB: SRGB { self == .yellow ? .black : .white }
    var onColor: Color { onRGB.color }

    /// Severity-coloured TEXT on a light or dark surface (yellow text would vanish on white, so
    /// it turns amber-brown in light mode).
    func textRGB(dark: Bool) -> SRGB {
        switch (self, dark) {
        case (.red, false): SRGB(0xB7, 0x1C, 0x1C)
        case (.red, true): SRGB(0xFF, 0x8A, 0x80)
        case (.yellow, false): SRGB(0x7A, 0x4F, 0x00)
        case (.yellow, true): SRGB(0xFF, 0xD5, 0x4F)
        case (.green, false): SRGB(0x1B, 0x5E, 0x20)
        case (.green, true): SRGB(0x81, 0xC7, 0x84)
        }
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

/// The Home list's status chip: a tinted capsule with readable text in light and dark mode.
extension RunRowStatus {
    var tintRGB: SRGB {
        switch self {
        case .processing: SRGB(0x00, 0x7A, 0xFF)
        case .failed: Severity.red.fillRGB
        case .partial: Severity.yellow.fillRGB
        case .ready: Severity.green.fillRGB
        }
    }

    static let chipTintOpacity = 0.18

    func textRGB(dark: Bool) -> SRGB {
        switch self {
        case .processing: dark ? SRGB(0x90, 0xCA, 0xF9) : SRGB(0x0D, 0x47, 0xA1)
        case .failed: Severity.red.textRGB(dark: dark)
        case .partial: Severity.yellow.textRGB(dark: dark)
        case .ready: Severity.green.textRGB(dark: dark)
        }
    }

    var chipText: Color { SRGB.adaptive(light: textRGB(dark: false), dark: textRGB(dark: true)) }
}
