import Foundation

/// A normalised vehicle identification number plus its ISO 3779 / North American check-digit result.
/// Only the shape and checksum are judged here; whether NHTSA can decode it is a separate question.
public struct VIN: Sendable, Equatable, Codable {
    public let value: String

    public enum Check: Sendable, Equatable {
        case valid, checksumMismatch, badCharacters, wrongLength
    }

    /// Longest input kept, so a pasted blob cannot explode. Anything past a valid 17 is wrong anyway.
    static let maxStoredLength = 64

    /// Normalises in this order: strip invisible format characters, whitespace and every kind of dash, uppercase,
    /// THEN clamp to 64 characters (stripping before clamping, so padding cannot push real characters out).
    public init(_ raw: String) {
        self.value = String(Self.normalise(raw).prefix(Self.maxStoredLength))
    }

    /// The same stripping and uppercasing as `init`, WITHOUT the 64-character clamp (for scanning long payloads).
    public static func normalise(_ raw: String) -> String {
        // Scalar level first: ZWJ/ZWNJ and the like fuse with the letter before them into one Character, so a
        // Character filter alone would keep them.
        var visible = String.UnicodeScalarView()
        visible.append(contentsOf: raw.unicodeScalars.filter { !invisibles.contains($0) })
        let stripped = String(visible).filter { !$0.isWhitespace && !isDash($0) }
        return stripped.uppercased()
    }

    public var check: Check {
        let chars = Array(value)
        guard chars.count == 17 else { return .wrongLength }
        var sum = 0
        for (index, char) in chars.enumerated() {
            guard let digit = Self.transliterate(char) else { return .badCharacters }
            sum += digit * Self.weights[index]
        }
        let remainder = sum % 11
        let expected: Character = remainder == 10 ? "X" : Character(String(remainder))
        return chars[8] == expected ? .valid : .checksumMismatch
    }

    /// Zero-width space, ZWNJ, ZWJ, zero-width no-break space (BOM), soft hyphen and word joiner: invisible
    /// characters that come along when a VIN is copied from a web page, a PDF or a message.
    private static let invisibles: Set<Unicode.Scalar> = ["\u{200B}", "\u{200C}", "\u{200D}", "\u{FEFF}", "\u{00AD}", "\u{2060}"]

    private static let weights = [8, 7, 6, 5, 4, 3, 2, 10, 0, 9, 8, 7, 6, 5, 4, 3, 2]

    /// Hyphen-minus, every Unicode dash punctuation (en/em dash, non-breaking hyphen, figure dash...) and the minus sign.
    private static func isDash(_ char: Character) -> Bool {
        guard char.unicodeScalars.count == 1, let scalar = char.unicodeScalars.first else { return false }
        return scalar.properties.generalCategory == .dashPunctuation || scalar == "\u{2212}"
    }

    /// Digits keep their value; letters use the standard map. I, O and Q are never legal.
    private static func transliterate(_ char: Character) -> Int? {
        guard char.isASCII else { return nil }
        if let digit = char.wholeNumberValue { return digit }
        switch char {
        case "A", "J": return 1
        case "B", "K", "S": return 2
        case "C", "L", "T": return 3
        case "D", "M", "U": return 4
        case "E", "N", "V": return 5
        case "F", "W": return 6
        case "G", "P", "X": return 7
        case "H", "Y": return 8
        case "R", "Z": return 9
        default: return nil
        }
    }
}
