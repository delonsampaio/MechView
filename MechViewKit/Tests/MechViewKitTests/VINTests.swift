import Foundation
import Testing
@testable import MechViewKit

struct VINTests {
    private let valid = "1HGCM82633A004352"
    private let validX = "1M8GDM9AXKP000007"

    @Test func validSampleVINPasses() {
        #expect(VIN(valid).value == valid)
        #expect(VIN(valid).check == .valid)
    }

    @Test func lowercaseSpacesAndDashesAreNormalised() {
        let vin = VIN(" 1hgcm-8263 3a004352\n")
        #expect(vin.value == valid)
        #expect(vin.check == .valid)
    }

    @Test func checkDigitXIsAccepted() {
        #expect(VIN(validX).check == .valid)
    }

    @Test func lowercaseXCheckDigitIsAccepted() {
        let vin = VIN(validX.lowercased())
        #expect(vin.value == validX)
        #expect(vin.check == .valid)
    }

    @Test func badChecksumIsMismatch() {
        // Change the 9th character from 3 to 4.
        #expect(VIN("1HGCM826" + "4" + "3A004352").check == .checksumMismatch)
        // X where the digit should be 3 is also a mismatch.
        #expect(VIN("1HGCM826" + "X" + "3A004352").check == .checksumMismatch)
    }

    @Test func lettersIOQAreBadCharacters() {
        for bad in ["I", "O", "Q"] {
            #expect(VIN("1HGCM8263" + "3A00435" + bad).check == .badCharacters)
        }
    }

    @Test func wrongLengthIsReported() {
        #expect(VIN(String(valid.dropLast())).check == .wrongLength)
        #expect(VIN(valid + "2").check == .wrongLength)
    }

    @Test func emojiAndNonASCIIAreBadCharacters() {
        // 17 characters long, so length passes and characters fail.
        #expect(VIN("1HGCM8263\u{1F44D}A004352").check == .badCharacters)
        #expect(VIN("1HGCM8263\u{00C9}A004352").check == .badCharacters)
    }

    @Test func hugePasteIsTruncatedAndWrongLength() {
        let vin = VIN(String(repeating: "A", count: 5000))
        #expect(vin.value.count == 64)
        #expect(vin.check == .wrongLength)
    }

    @Test func emptyIsWrongLength() {
        #expect(VIN("").value == "")
        #expect(VIN("").check == .wrongLength)
        #expect(VIN(" - ").check == .wrongLength)
    }

    @Test func unicodeDashesAreStripped() {
        // en dash, em dash, non-breaking hyphen, minus sign, figure dash
        let dashes = ["\u{2013}", "\u{2014}", "\u{2011}", "\u{2212}", "\u{2012}"]
        for dash in dashes {
            let vin = VIN("1HGCM826" + dash + "33A004352")
            #expect(vin.value == valid)
            #expect(vin.check == .valid)
        }
    }

    @Test func spacesBeyondTheClampAreStrippedFirst() {
        let vin = VIN(String(repeating: " ", count: 100) + valid + String(repeating: "-", count: 100))
        #expect(vin.value == valid)
        #expect(vin.check == .valid)
    }

    @Test func invisibleFormatCharactersAreStripped() {
        // zero-width space, ZWNJ, ZWJ, BOM / zero-width no-break space, soft hyphen, word joiner
        let invisibles = ["\u{200B}", "\u{200C}", "\u{200D}", "\u{FEFF}", "\u{00AD}", "\u{2060}"]
        for mark in invisibles {
            // In the middle, after a letter (ZWJ/ZWNJ would otherwise fuse with it into one Character), and at the ends.
            let vin = VIN(mark + "1HGCM" + mark + "82633A004352" + mark)
            #expect(vin.value == valid, "U+\(String(mark.unicodeScalars.first!.value, radix: 16, uppercase: true))")
            #expect(vin.check == .valid)
        }
        // Text pasted from a web page or a PDF, with several of them mixed with spaces and dashes.
        let pasted = "\u{FEFF} 1HG\u{00AD}CM\u{200B}-8263\u{2060}3A\u{200D}004\u{200C}352 \n"
        #expect(VIN(pasted).value == valid)
        #expect(VIN(pasted).check == .valid)
        // A zero-width character alone is empty.
        #expect(VIN("\u{200B}\u{FEFF}").value == "")
    }

    @Test func invisiblesBeyondTheClampAreStrippedFirst() {
        let vin = VIN(String(repeating: "\u{200B}", count: 100) + valid + String(repeating: "\u{00AD}", count: 100))
        #expect(vin.value == valid)
    }

    @Test func codableRoundTrips() throws {
        let data = try JSONEncoder().encode(VIN(valid))
        #expect(try JSONDecoder().decode(VIN.self, from: data) == VIN(valid))
    }
}
