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

        // A line's best reading (alternativeRank 0) that already validates makes its alternatives redundant.
        let topValidLines = Set(zip(items, tokenised).compactMap { item, tokens -> Int? in
            guard item.kind == .text, item.alternativeRank == 0, let line = item.lineIndex else { return nil }
            let validates = textStrings(from: tokens).contains { part in
                let mapped = mapOIQ(part.string)
                return !isDegenerate(mapped) && VIN(mapped).check == .valid
            }
            return validates ? line : nil
        })

        var found: [VINCandidate] = []
        // Set by reads that are certain enough to hide guesses: barcodes, exact single-token or VIN-cued reads,
        // and genuine O/I/Q-mapped reads. "Uncertain valid" tier-3 rows do not set it.
        var hasSuppressingRead = false
        // O/I/Q-mapped strings that still fail the checksum; tried with one swap only if nothing better validates.
        var swapPending: [(mapped: String, confidence: Float?)] = []
        // Checksum-mismatch rows near the word VIN, gated exactly like swaps.
        var mismatchPending: [VINCandidate] = []

        for (item, tokens) in zip(items, tokenised) {
            switch item.kind {
            case .barcode:
                // Barcodes are accepted only as an exact valid token: no mapping, swaps, joins or mismatch tier.
                for token in tokens {
                    if let vin = seventeen(from: token), !isDegenerate(vin), VIN(vin).check == .valid {
                        found.append(VINCandidate(vin: vin, tier: .barcodeValid, source: source, confidence: item.confidence))
                        hasSuppressingRead = true
                    }
                }
            case .text:
                let nearVINWord = tokens.contains(vinWord) || item.lineIndex.map {
                    vinWordLines.contains($0) || vinWordLines.contains($0 - 1)
                } == true
                let isAlternative = item.alternativeRank > 0
                // A lower-confidence alternative of a line whose best reading validated adds nothing.
                if isAlternative, let line = item.lineIndex, topValidLines.contains(line) { continue }
                for part in textStrings(from: tokens) {
                    let raw = part.string
                    let mapped = mapOIQ(raw)
                    // 17 zeros or ones pass the check digit; a single repeated character is never a real VIN.
                    guard !isDegenerate(mapped) else { continue }
                    // Valid only from a lower-confidence reading: an alternative whose line's best reading failed
                    // (about 1 in 11 wrong readings passes the check digit), or a join of separate fields away
                    // from the word VIN (door-jamb stickers are full of numeric fields). Shown as tier 3 with
                    // "Verify characters", and never hides swaps or mismatch rows.
                    let uncertain = isAlternative || (part.isJoin && !nearVINWord)
                    if VIN(raw).check == .valid {
                        found.append(VINCandidate(vin: raw, tier: uncertain ? .textValidAfterOIQMapping : .textValid,
                                                  source: source, confidence: item.confidence))
                        if !uncertain { hasSuppressingRead = true }
                        continue
                    }
                    let mappedCheck = VIN(mapped).check
                    if mappedCheck == .valid {
                        found.append(VINCandidate(vin: mapped, tier: .textValidAfterOIQMapping, source: source, confidence: item.confidence))
                        if !uncertain { hasSuppressingRead = true }
                        continue
                    }
                    guard mappedCheck == .checksumMismatch else { continue }
                    swapPending.append((mapped, item.confidence))
                    if nearVINWord {
                        mismatchPending.append(VINCandidate(vin: mapped, tier: .checksumMismatchNearVIN, source: source, confidence: item.confidence))
                    }
                }
            }
        }

        // Gating across the whole batch: a legal-character swap or a checksum-mismatch row is a guess, so it is
        // offered only when no certain read (barcode, exact text, genuine O/I/Q-mapped) validates anywhere in this
        // batch (topCandidates(3) alternatives would otherwise add bogus rows next to an exact read).
        if !hasSuppressingRead {
            for pending in swapPending {
                for vin in oneSwapRepairs(of: pending.mapped) where !isDegenerate(vin) {
                    found.append(VINCandidate(vin: vin, tier: .textValidAfterOneSwap, source: source, confidence: pending.confidence))
                }
            }
            found.append(contentsOf: mismatchPending)
        }

        let ranked = dedupe(found).enumerated().sorted { lhs, rhs in
            if lhs.element.tier != rhs.element.tier { return lhs.element.tier < rhs.element.tier }
            let left = lhs.element.confidence ?? -.infinity, right = rhs.element.confidence ?? -.infinity
            if left != right { return left > right }
            return lhs.offset < rhs.offset
        }
        return ranked.prefix(limit).map(\.element)
    }

    /// Combines per-frame candidate lists: a VIN keeps its best tier and counts every frame that saw it. Each
    /// per-frame list is deduplicated first (best tier kept, the largest `seenInFrames` taken, never summed), so a
    /// VIN listed twice in one frame counts once. Tier always ranks first, then the number of frames, then
    /// confidence, so repeats of a swapped read never outrank an unmodified valid one. Checksum-mismatch rows are
    /// dropped when any valid tier exists in the merged set.
    public static func merge(_ perFrame: [[VINCandidate]], limit: Int = 5) -> [VINCandidate] {
        guard limit > 0 else { return [] }
        var order: [String] = []
        var byVIN: [String: VINCandidate] = [:]
        for frame in perFrame {
            for candidate in dedupeFrame(frame) {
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
        let hasValid = byVIN.values.contains { $0.tier <= .textValidAfterOneSwap }
        let kept = order.enumerated().compactMap { index, vin in byVIN[vin].map { (index, $0) } }
            .filter { !hasValid || $0.1.tier != .checksumMismatchNearVIN }
        let ranked = kept.sorted { lhs, rhs in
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
    /// A token holding any non-ASCII scalar other than the invisibles `VIN.normalise` strips becomes a
    /// placeholder that can never validate and breaks a join run, checked BEFORE uppercasing so `ß` (-> SS),
    /// `ﬁ` (-> FI) or dotless `ı` (-> I) cannot turn into legal ASCII or change length.
    static func tokens(in text: String) -> [String] {
        text.split { $0.isWhitespace || $0.isPunctuation || $0.isSymbol }
            .map { piece -> String in
                let raw = String(piece)
                let asciiOnly = raw.unicodeScalars.allSatisfy { $0.isASCII || VIN.normalise(String($0)).isEmpty }
                return asciiOnly ? VIN.normalise(raw) : nonASCIIPlaceholder
            }
            .filter { !$0.isEmpty }
    }

    private static let nonASCIIPlaceholder = "\u{FFFD}"

    /// Every character the same (17 zeros, 17 ones, 17 fives...).
    private static func isDegenerate(_ string: String) -> Bool {
        Set(string).count <= 1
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
    /// 17 characters (flagged `isJoin`). The word VIN and non-ASCII tokens break a run.
    private static func textStrings(from tokens: [String]) -> [(string: String, isJoin: Bool)] {
        var result = tokens.compactMap(seventeen(from:)).map { (string: $0, isJoin: false) }
        for start in tokens.indices {
            var joined = ""
            for index in start..<tokens.count {
                let token = tokens[index]
                guard token != vinWord, isASCIIAlphanumeric(token) else { break }
                joined += token
                if joined.count >= 17 {
                    if joined.count == 17, index > start { result.append((joined, true)) }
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

    /// One entry per VIN within a single frame: best tier (then higher confidence), largest `seenInFrames`.
    private static func dedupeFrame(_ frame: [VINCandidate]) -> [VINCandidate] {
        let frames = Dictionary(frame.map { ($0.vin, $0.seenInFrames) }, uniquingKeysWith: max)
        return dedupe(frame).map {
            VINCandidate(vin: $0.vin, tier: $0.tier, source: $0.source, seenInFrames: frames[$0.vin] ?? 1, confidence: $0.confidence)
        }
    }

    private static func maxConfidence(_ lhs: Float?, _ rhs: Float?) -> Float? {
        switch (lhs, rhs) {
        case let (l?, r?): return max(l, r)
        default: return lhs ?? rhs
        }
    }
}
