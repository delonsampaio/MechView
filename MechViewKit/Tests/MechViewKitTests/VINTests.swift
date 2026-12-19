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

    @Test func codableRoundTrips() throws {
        let data = try JSONEncoder().encode(VIN(valid))
        #expect(try JSONDecoder().decode(VIN.self, from: data) == VIN(valid))
    }
}
