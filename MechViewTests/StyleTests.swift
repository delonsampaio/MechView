import MechViewKit
import Testing
@testable import MechView

/// WCAG AA (4.5:1) for every text/background pair the report and Home screens draw.
struct StyleTests {
    private static let aa = 4.5
    private static let lightSurface = SRGB.white
    private static let darkSurface = SRGB(0x1C, 0x1C, 0x1E)  // grouped list row, dark mode

    @Test(arguments: Severity.allCases)
    func textOnSeverityFillIsReadable(_ severity: Severity) {
        let ratio = severity.onRGB.contrast(with: severity.fillRGB)
        #expect(ratio >= Self.aa, "\(severity): \(ratio)")
    }

    @Test func uiRedIsDarkerThanTheBakedArrowRedButArrowsKeepTheirColour() {
        let baked = AnnotatedImageRenderer.rgb(for: .red)
        #expect((baked.r, baked.g, baked.b) == (0xE5, 0x39, 0x35), "SPEC section 9 arrow colour is unchanged")
        #expect(Severity.red.fillRGB != SRGB(baked.r, baked.g, baked.b))
        for severity in [Severity.yellow, .green] {
            let arrow = AnnotatedImageRenderer.rgb(for: severity)
            #expect(severity.fillRGB == SRGB(arrow.r, arrow.g, arrow.b))
        }
    }

    @Test(arguments: [RunRowStatus.processing, .failed, .partial, .ready], [false, true])
    func chipTextIsReadableOnItsTint(_ status: RunRowStatus, _ dark: Bool) {
        let surface = dark ? Self.darkSurface : Self.lightSurface
        let background = status.tintRGB.blended(RunRowStatus.chipTintOpacity, over: surface)
        let ratio = status.textRGB(dark: dark).contrast(with: background)
        #expect(ratio >= Self.aa, "\(status) dark=\(dark): \(ratio)")
    }

    @Test(arguments: Severity.allCases, [false, true])
    func severityTextIsReadableOnSurfaces(_ severity: Severity, _ dark: Bool) {
        let surface = dark ? Self.darkSurface : Self.lightSurface
        let ratio = severity.textRGB(dark: dark).contrast(with: surface)
        #expect(ratio >= Self.aa, "\(severity) dark=\(dark): \(ratio)")
    }
}
