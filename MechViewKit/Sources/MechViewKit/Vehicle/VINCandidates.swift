import Foundation

/// One thing the on-device reader saw in an image: a barcode payload or one text observation (one of its top
/// candidates). Held in memory only; never persisted or logged.
public struct RecognizedItem: Sendable, Equatable {
    public enum Kind: Sendable {
        case barcode, text
    }

    public let kind: Kind
    public let text: String
    public let confidence: Float?
    /// Reading order of the text observation, so the extractor can look at the previous line. Alternative top
    /// candidates of one observation share an index. `nil` means the order is unknown.
    public let lineIndex: Int?
    /// Position of this reading among the observation's top candidates: 0 = the reader's best reading, 1 and 2 =
    /// lower-confidence alternatives. Barcodes are always 0.
    public let alternativeRank: Int

    public init(kind: Kind, text: String, confidence: Float?, lineIndex: Int?, alternativeRank: Int = 0) {
        self.kind = kind
        self.text = text
        self.confidence = confidence
        self.lineIndex = lineIndex
        self.alternativeRank = alternativeRank
    }
}

/// A possible VIN found in a photo or a video frame, with how much it can be trusted.
public struct VINCandidate: Sendable, Equatable, Identifiable {
    /// Lower is more trustworthy. Swapped and mismatch candidates always rank below unmodified valid reads.
    public enum Tier: Int, Sendable, Comparable {
        case barcodeValid = 0
        case textValid
        /// Valid only after O->0, I->1, Q->0 mapping, OR valid only from a lower-confidence reading (an OCR
        /// alternative whose line's best reading failed, or a multi-token join away from the word VIN). Both
        /// carry "Verify characters".
        case textValidAfterOIQMapping
        case textValidAfterOneSwap
        case checksumMismatchNearVIN

        public static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public enum Source: Sendable, Equatable {
        case photo
        case video(seconds: Double)
    }

    public let vin: String
    public let tier: Tier
    public let source: Source
    public var seenInFrames: Int
    public let confidence: Float?

    public var id: String { vin }

    /// "Verify characters": valid only after O/I/Q mapping, only from a lower-confidence reading, or after one
    /// legal-character swap.
    public var needsVerification: Bool {
        tier == .textValidAfterOIQMapping || tier == .textValidAfterOneSwap
    }

    /// "Checksum doesn't match: confirm manually".
    public var checksumMismatch: Bool { tier == .checksumMismatchNearVIN }

    public var isBarcode: Bool { tier == .barcodeValid }

    public init(vin: String, tier: Tier, source: Source, seenInFrames: Int = 1, confidence: Float?) {
        self.vin = vin
        self.tier = tier
        self.source = source
        self.seenInFrames = seenInFrames
        self.confidence = confidence
    }
}
