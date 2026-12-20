import Foundation

/// Turns what the on-device reader saw into ranked, check-digit-judged VIN candidates. Pure and in-memory.
///
/// Candidates come only from DELIMITED tokens (split on whitespace, punctuation and symbols), never from sliding
/// windows over an unbroken string: a 17-character window over a long part-number barcode passes the check digit
/// about once in 11 positions and would show a random number as a certain VIN.
public enum VINCandidateExtractor {
    public static func candidates(from items: [RecognizedItem], source: VINCandidate.Source, limit: Int = 5) -> [VINCandidate] {
        guard limit > 0 else { return [] }

        let tokenised = items.map { tokens(in: $0.text) }
        let vinWordLines = Set(zip(items, tokenised).compactMap { item, tokens in
            item.kind == .text && tokens.contains(vinWord) ? item.lineIndex : nil
        })

        var found: [VINCandidate] = []
        // O/I/Q-mapped strings that still fail the checksum; tried with one swap only if nothing better validates.
        var swapPending: [(mapped: String, confidence: Float?)] = []

        for (item, tokens) in zip(items, tokenised) {
            switch item.kind {
            case .barcode:
                // Barcodes are accepted only as an exact valid token: no mapping, swaps, joins or mismatch tier.
                for token in tokens {
                    if let vin = seventeen(from: token), VIN(vin).check == .valid {
                        found.append(VINCandidate(vin: vin, tier: .barcodeValid, source: source, confidence: item.confidence))
                    }
                }
            case .text:
                let nearVINWord = tokens.contains(vinWord) || item.lineIndex.map {
                    vinWordLines.contains($0) || vinWordLines.contains($0 - 1)
                } == true
                for raw in textStrings(from: tokens) {
                    if VIN(raw).check == .valid {
                        found.append(VINCandidate(vin: raw, tier: .textValid, source: source, confidence: item.confidence))
                        continue
                    }
                    let mapped = mapOIQ(raw)
                    let mappedCheck = VIN(mapped).check
                    if mappedCheck == .valid {
                        found.append(VINCandidate(vin: mapped, tier: .textValidAfterOIQMapping, source: source, confidence: item.confidence))
                        continue
                    }
                    guard mappedCheck == .checksumMismatch else { continue }
                    swapPending.append((mapped, item.confidence))
                    if nearVINWord {
                        found.append(VINCandidate(vin: mapped, tier: .checksumMismatchNearVIN, source: source, confidence: item.confidence))
                    }
                }
            }
        }

        // Swap gating across the whole batch: a legal-character swap is a guess, so it is offered only when no
        // unmodified or O/I/Q-mapped read validates anywhere in this batch (topCandidates(3) alternatives would
        // otherwise add bogus swaps next to an exact read).
        if !found.contains(where: { $0.tier <= .textValidAfterOIQMapping }) {
            for pending in swapPending {
                for vin in oneSwapRepairs(of: pending.mapped) {
                    found.append(VINCandidate(vin: vin, tier: .textValidAfterOneSwap, source: source, confidence: pending.confidence))
                }
            }
        }

        let ranked = dedupe(found).enumerated().sorted { lhs, rhs in
            if lhs.element.tier != rhs.element.tier { return lhs.element.tier < rhs.element.tier }
            let left = lhs.element.confidence ?? -.infinity, right = rhs.element.confidence ?? -.infinity
            if left != right { return left > right }
            return lhs.offset < rhs.offset
        }
        return ranked.prefix(limit).map(\.element)
    }

    /// Combines per-frame candidate lists: a VIN keeps its best tier and counts every frame that saw it. Tier
    /// always ranks first, then the number of frames, then confidence, so repeats of a swapped read never
    /// outrank an unmodified valid one.
    public static func merge(_ perFrame: [[VINCandidate]], limit: Int = 5) -> [VINCandidate] {
        guard limit > 0 else { return [] }
        var order: [String] = []
        var byVIN: [String: VINCandidate] = [:]
        for frame in perFrame {
            for candidate in frame {
                guard let existing = byVIN[candidate.vin] else {
                    order.append(candidate.vin)
                    byVIN[candidate.vin] = candidate
                    continue
                }
                let frames = existing.seenInFrames + candidate.seenInFrames
                let best: VINCandidate
                if candidate.tier < existing.tier {
                    best = candidate
                } else if candidate.tier == existing.tier {
                    best = VINCandidate(vin: existing.vin, tier: existing.tier, source: existing.source,
                                        confidence: maxConfidence(existing.confidence, candidate.confidence))
                } else {
                    best = existing
                }
                byVIN[candidate.vin] = VINCandidate(vin: best.vin, tier: best.tier, source: best.source,
                                                    seenInFrames: frames, confidence: best.confidence)
            }
        }
        let ranked = order.enumerated().compactMap { index, vin in byVIN[vin].map { (index, $0) } }.sorted { lhs, rhs in
            if lhs.1.tier != rhs.1.tier { return lhs.1.tier < rhs.1.tier }
            if lhs.1.seenInFrames != rhs.1.seenInFrames { return lhs.1.seenInFrames > rhs.1.seenInFrames }
            let left = lhs.1.confidence ?? -.infinity, right = rhs.1.confidence ?? -.infinity
            if left != right { return left > right }
            return lhs.0 < rhs.0
        }
        return ranked.prefix(limit).map(\.1)
    }

    // MARK: - Tokens

    private static let vinWord = "VIN"

    /// Splits on whitespace, punctuation (every dash included) and symbols, then normalises each token like `VIN`
    /// (invisible format characters stripped, uppercased). Empty tokens are dropped.
    static func tokens(in text: String) -> [String] {
        text.split { $0.isWhitespace || $0.isPunctuation || $0.isSymbol }
            .map { VIN.normalise(String($0)) }
            .filter { !$0.isEmpty }
    }

    /// Only plain ASCII letters and digits can be part of a VIN.
    private static func isASCIIAlphanumeric(_ token: String) -> Bool {
        token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// A token of exactly 17 legal-alphabet characters, or 18 with a leading `I` (the Code 39 import marker) stripped.
    private static func seventeen(from token: String) -> String? {
        guard isASCIIAlphanumeric(token) else { return nil }
        if token.count == 17 { return token }
        if token.count == 18, token.first == "I" { return String(token.dropFirst()) }
        return nil
    }

    /// Single 17-character tokens plus runs of two or more consecutive tokens on the line whose join is EXACTLY
    /// 17 characters. The word VIN and non-ASCII tokens break a run.
    private static func textStrings(from tokens: [String]) -> [String] {
        var result = tokens.compactMap(seventeen(from:))
        for start in tokens.indices {
            var joined = ""
            for index in start..<tokens.count {
                let token = tokens[index]
                guard token != vinWord, isASCIIAlphanumeric(token) else { break }
                joined += token
                if joined.count >= 17 {
                    if joined.count == 17, index > start { result.append(joined) }
                    break
                }
            }
        }
        return result
    }

    // MARK: - Repairs

    /// I, O and Q never appear in a VIN; OCR confuses them with 1 and 0.
    private static func mapOIQ(_ string: String) -> String {
        String(string.map { char -> Character in
            switch char {
            case "O", "Q": return "0"
            case "I": return "1"
            default: return char
            }
        })
    }

    private static let swapPairs: [Character: Character] = ["S": "5", "5": "S", "B": "8", "8": "B", "Z": "2", "2": "Z"]

    /// Every VIN that validates after changing exactly ONE S/5, B/8 or Z/2 character. Never two.
    private static func oneSwapRepairs(of string: String) -> [String] {
        let chars = Array(string)
        var repairs: [String] = []
        for (index, char) in chars.enumerated() {
            guard let replacement = swapPairs[char] else { continue }
            var swapped = chars
            swapped[index] = replacement
            let candidate = String(swapped)
            if VIN(candidate).check == .valid { repairs.append(candidate) }
        }
        return repairs
    }

    // MARK: - Ranking

    /// One entry per VIN, keeping the best tier (then the higher confidence), in first-seen order.
    private static func dedupe(_ candidates: [VINCandidate]) -> [VINCandidate] {
        var order: [String] = []
        var best: [String: VINCandidate] = [:]
        for candidate in candidates {
            guard let existing = best[candidate.vin] else {
                order.append(candidate.vin)
                best[candidate.vin] = candidate
                continue
            }
            if candidate.tier < existing.tier
                || (candidate.tier == existing.tier && (candidate.confidence ?? -.infinity) > (existing.confidence ?? -.infinity)) {
                best[candidate.vin] = candidate
            }
        }
        return order.compactMap { best[$0] }
    }

    private static func maxConfidence(_ lhs: Float?, _ rhs: Float?) -> Float? {
        switch (lhs, rhs) {
        case let (l?, r?): return max(l, r)
        default: return lhs ?? rhs
        }
    }
}
