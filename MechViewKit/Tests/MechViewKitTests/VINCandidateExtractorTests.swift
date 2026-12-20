import Foundation
import Testing
@testable import MechViewKit

struct VINCandidateExtractorTests {
    private let honda = "1HGCM82633A004352"
    private let mercedes = "1M8GDM9AXKP000007"

    private func text(_ string: String, line: Int? = 0, confidence: Float? = 0.9, rank: Int = 0) -> RecognizedItem {
        RecognizedItem(kind: .text, text: string, confidence: confidence, lineIndex: line, alternativeRank: rank)
    }

    private func barcode(_ string: String) -> RecognizedItem {
        RecognizedItem(kind: .barcode, text: string, confidence: nil, lineIndex: nil)
    }

    private func extract(_ items: [RecognizedItem], limit: Int = 5) -> [VINCandidate] {
        VINCandidateExtractor.candidates(from: items, source: .photo, limit: limit)
    }

    /// A 17-digit VIN-shaped string with a correct check digit, built from a serial number.
    private func makeValidVIN(serial: Int) -> String {
        let tail = String(format: "%06d", serial)
        for check in ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "X"] {
            let candidate = "1HGCM826" + check + "3A" + tail
            if VIN(candidate).check == .valid { return candidate }
        }
        Issue.record("no check digit found")
        return ""
    }

    // MARK: Barcodes

    @Test func validBarcodeTokenIsTierBarcodeValid() {
        let result = extract([barcode(honda)])
        #expect(result.count == 1)
        #expect(result.first?.vin == honda)
        #expect(result.first?.tier == .barcodeValid)
        #expect(result.first?.source == .photo)
        #expect(result.first?.seenInFrames == 1)
    }

    @Test func eighteenCharTokenWithLeadingIIsStripped() {
        let result = extract([barcode("I" + honda)])
        #expect(result.map(\.vin) == [honda])
        #expect(result.first?.tier == .barcodeValid)
    }

    @Test func invalidChecksumBarcodeIsRejected() {
        let bad = "1HGCM826" + "4" + "3A004352"
        #expect(VIN(bad).check == .checksumMismatch)
        #expect(extract([barcode(bad)]).isEmpty)
        // Even next to the word VIN, a barcode never yields a mismatch or repaired candidate.
        #expect(extract([barcode("VIN " + bad), barcode("1HGCMB2633A004352"), barcode("1HGCM82633AOO4352")]).isEmpty)
    }

    @Test func nonVINBarcodesAreRejected() {
        let payloads = [
            "DOT U2LL LMLR 5107",                  // tire DOT code
            "4006381333931",                       // EAN-13
            "https://example.com/parts?id=12345",  // URL
            "00123456789012345678",                // GS1 SSCC-style, 20 digits
            "9400111899223100012345678901",        // tracking number, 28 digits
        ]
        for payload in payloads {
            #expect(extract([barcode(payload)]).isEmpty, "\(payload)")
        }
    }

    @Test func longUnbrokenAlphanumericBarcodeNeverYieldsASlidingWindowVIN() {
        let payload = "291417776317066907439150008063"
        #expect(payload.count == 30)
        // Proof the test bites: some 17-character window of this payload passes the check digit.
        let chars = Array(payload)
        let passingWindows = (0...(chars.count - 17)).filter { VIN(String(chars[$0..<($0 + 17)])).check == .valid }
        #expect(!passingWindows.isEmpty)
        #expect(extract([barcode(payload)]).isEmpty)
        #expect(extract([text(payload)]).isEmpty)
    }

    @Test func delimitedMultiFieldPayloadFindsTheEmbeddedVIN() {
        for separator in ["|", ";", ",", " "] {
            let payload = ["SHOP42", honda, "ACCORD", "2003"].joined(separator: separator)
            let result = extract([barcode(payload)])
            #expect(result.map(\.vin) == [honda], "separator \(separator)")
            #expect(result.first?.tier == .barcodeValid)
        }
    }

    @Test func vinPastCharacter64InALongPayloadIsFound() {
        let prefix = "DEALER=EXAMPLE MOTORS;STOCK=A12345;LOT=NORTH;NOTE=FRONT ROW BY THE GATE;"
        #expect(prefix.count > 70)
        let result = extract([barcode(prefix + "VIN=" + honda + ";END")])
        #expect(result.map(\.vin) == [honda])
        #expect(result.first?.tier == .barcodeValid)
    }

    // MARK: Text tokens

    @Test func textTokenOfExactly17IsFound() {
        let result = extract([text("VIN " + honda)])
        #expect(result.map(\.vin) == [honda])
        #expect(result.first?.tier == .textValid)
        #expect(result.first?.confidence == 0.9)
    }

    @Test func adjacentTokensJoinedToExactly17AreFound() {
        // Fix round 2: a join is certain only on or right after a line with the word VIN; otherwise tier 3.
        let cued = extract([text("VIN 1HGCM 82633 A004352")])
        #expect(cued.map(\.vin) == [honda])
        #expect(cued.first?.tier == .textValid)
        let bare = extract([text("1HGCM 82633 A004352")])
        #expect(bare.map(\.vin) == [honda])
        #expect(bare.first?.tier == .textValidAfterOIQMapping)
        #expect(bare.first?.needsVerification == true)
    }

    @Test func tokensJoiningToMoreThan17AreNotJoined() {
        // 6 + 5 + 7 = 18: no run of these tokens is exactly 17 characters.
        #expect(extract([text("X1HGCM 82633 A004352")]).isEmpty)
        // An 18-character token is not trimmed to 17 (only a leading I is stripped).
        #expect(extract([text("X" + honda)]).isEmpty)
        // Tokens from different observations are never joined.
        #expect(extract([text("1HGCM 82633", line: 0), text("A004352", line: 1)]).isEmpty)
    }

    @Test func spacesAndDashesAreStripped() {
        for input in ["1HGCM-82633-A004352", "1hgcm 8263\u{2013}3a004352", " 1HGCM\u{2014}82633\u{2014}A004352 "] {
            // Dashes and spaces split tokens, so these are joins: certain only next to the word VIN (fix round 2).
            let result = extract([text("VIN", line: 0), text(input, line: 1)])
            #expect(result.map(\.vin) == [honda], "\(input)")
            #expect(result.first?.tier == .textValid)
            #expect(extract([text(input)]).first?.tier == .textValidAfterOIQMapping)
        }
    }

    @Test func OIQMappingValidatesAndIsFlagged() {
        for input in ["1HGCM82633AOO4352", "IHGCM82633A004352", "1HGCM82633A0Q4352"] {
            let result = extract([text(input)])
            #expect(result.map(\.vin) == [honda], "\(input)")
            #expect(result.first?.tier == .textValidAfterOIQMapping)
            #expect(result.first?.needsVerification == true)
        }
    }

    // MARK: Swaps

    @Test func swapOnlyWhenNothingElseInTheBatchValidates() {
        // topCandidates(3) style: an exact read plus a misread alternative of a different VIN-shaped line.
        let bogus = "1HGCMB2633A0042S2"  // one swap away from 1HGCMB2633A004252, a different "valid" VIN
        #expect(VIN(bogus).check != .valid)
        let alone = extract([text(bogus)])
        #expect(alone.map(\.tier) == [.textValidAfterOneSwap])  // proof the bogus line alone yields a swap
        let result = extract([text(honda, confidence: 0.5), text(bogus, confidence: 0.95)])
        #expect(result.map(\.vin) == [honda])
        #expect(!result.contains { $0.tier == .textValidAfterOneSwap })
        // An O/I/Q-mapped valid read also blocks swaps.
        let mapped = extract([text("1HGCM82633AOO4352"), text(bogus)])
        #expect(mapped.map(\.vin) == [honda])
        #expect(mapped.first?.tier == .textValidAfterOIQMapping)
        // So does a valid barcode.
        #expect(extract([barcode(mercedes), text(bogus)]).map(\.vin) == [mercedes])
    }

    @Test func oneSwapValidatesAndIsLowestValidTier() {
        let misread = "1HGCMB2633A004352"  // 8 read as B
        let result = extract([text(misread)])
        #expect(result.map(\.vin) == [honda])
        #expect(result.first?.tier == .textValidAfterOneSwap)
        #expect(result.first?.needsVerification == true)
        #expect(VINCandidate.Tier.textValidAfterOneSwap > .textValidAfterOIQMapping)
        #expect(VINCandidate.Tier.textValidAfterOneSwap < .checksumMismatchNearVIN)
        // Near VIN, one line can yield both the labelled repair and the raw mismatch row.
        let nearVIN = extract([text("VIN " + misread)])
        #expect(nearVIN.map(\.vin) == [honda, misread])
        #expect(nearVIN.map(\.tier) == [.textValidAfterOneSwap, .checksumMismatchNearVIN])
    }

    @Test func twoSwapsAreNeverTried() {
        let twoAway = "1HGCMB2633A00435Z"  // 8 read as B and 2 read as Z
        #expect(VIN(twoAway).check != .valid)
        #expect(extract([text(twoAway)]).isEmpty)
        // Near the word VIN it shows only as the raw tier-5 mismatch row, never repaired to the real VIN.
        let nearVIN = extract([text("VIN " + twoAway)])
        #expect(nearVIN.map(\.vin) == [twoAway])
        #expect(nearVIN.map(\.tier) == [.checksumMismatchNearVIN])
    }

    @Test func OIQPlusOneSwapIsConsideredInOnePass() {
        let result = extract([text("1HGCMB2633A0O4352")])  // O for 0 and B for 8
        #expect(result.map(\.vin) == [honda])
        #expect(result.first?.tier == .textValidAfterOneSwap)
    }

    @Test func swapNeverOutranksUnmodifiedValidViaMerge() {
        let swapFrame = VINCandidateExtractor.candidates(from: [text("1HGCMB2633A004352")], source: .video(seconds: 1))
        let exactFrame = VINCandidateExtractor.candidates(from: [text(mercedes, confidence: 0.3)], source: .video(seconds: 9))
        let merged = VINCandidateExtractor.merge([swapFrame, swapFrame, swapFrame, swapFrame, exactFrame])
        #expect(merged.map(\.vin) == [mercedes, honda])
        #expect(merged.last?.seenInFrames == 4)
    }

    // MARK: Checksum mismatch near "VIN"

    @Test func checksumMismatchOnlyWhenTheWordVINIsOnTheSameOrThePreviousObservation() {
        let mismatch = "1HGCM826" + "4" + "3A004352"
        #expect(VIN(mismatch).check == .checksumMismatch)

        let sameLine = extract([text("VIN: " + mismatch)])
        #expect(sameLine.map(\.vin) == [mismatch])
        #expect(sameLine.first?.tier == .checksumMismatchNearVIN)

        let previousLine = extract([text("vin", line: 3), text(mismatch, line: 4)])
        #expect(previousLine.map(\.tier) == [.checksumMismatchNearVIN])

        #expect(extract([text("VIN", line: 0), text(mismatch, line: 2)]).isEmpty)   // two lines up
        #expect(extract([text("VIN", line: 5), text(mismatch, line: 4)]).isEmpty)   // the line after
        #expect(extract([text("VIN", line: nil), text(mismatch, line: nil)]).isEmpty)  // unknown order
        #expect(extract([text("VINTAGE " + mismatch)]).isEmpty)  // the word must be VIN itself
    }

    @Test func randomSeventeenCharTextWithoutVINWordIsNotAMismatchCandidate() {
        let mismatch = "1HGCM826" + "4" + "3A004352"
        #expect(VIN(mismatch).check == .checksumMismatch)
        #expect(extract([text(mismatch), text("PART NO " + mismatch, line: 1)]).isEmpty)
    }

    // MARK: Ranking, dedupe, cap

    @Test func dedupeKeepsBestTier() {
        let result = extract([text("1HGCM82633AOO4352"), barcode(honda), text(honda)])
        #expect(result.count == 1)
        #expect(result.first?.tier == .barcodeValid)

        let textOnly = extract([text("1HGCM82633AOO4352", confidence: 0.99), text(honda, confidence: 0.4)])
        #expect(textOnly.count == 1)
        #expect(textOnly.first?.tier == .textValid)
    }

    @Test func cappedAtFive() {
        let vins = (1...7).map { makeValidVIN(serial: $0) }
        #expect(Set(vins).count == 7)
        // Equal tier and confidence: the first five by input order survive.
        let result = extract(vins.enumerated().map { text($1, line: $0) })
        #expect(result.map(\.vin) == Array(vins.prefix(5)))
        #expect(extract(vins.map { text($0) }, limit: 2).map(\.vin) == Array(vins.prefix(2)))
        let merged = VINCandidateExtractor.merge(vins.map { [VINCandidate(vin: $0, tier: .textValid, source: .photo, seenInFrames: 1, confidence: nil)] })
        #expect(merged.map(\.vin) == Array(vins.prefix(5)))
    }

    // MARK: Fix round 1

    @Test func mismatchIsGatedLikeSwapsWithinTheBatch() {
        let mismatch = "1HGCM826" + "4" + "3A004352"
        #expect(VIN(mismatch).check == .checksumMismatch)
        // An exact read plus a mismatched "VIN ..." alternative: only the exact read.
        let withValid = extract([text(honda, confidence: 0.4), text("VIN " + mismatch, confidence: 0.95)])
        #expect(withValid.map(\.vin) == [honda])
        #expect(withValid.map(\.tier) == [.textValid])
        // An O/I/Q-mapped valid read and a valid barcode gate it too.
        #expect(extract([text("1HGCM82633AOO4352"), text("VIN " + mismatch)]).map(\.vin) == [honda])
        #expect(extract([barcode(mercedes), text("VIN " + mismatch)]).map(\.vin) == [mercedes])
        // A lone mismatch line near VIN still yields the tier-5 row.
        #expect(extract([text("VIN " + mismatch)]).map(\.tier) == [.checksumMismatchNearVIN])
    }

    @Test func mergeDropsMismatchWhenAnyValidTierExists() {
        let mismatch = "1HGCM826" + "4" + "3A004352"
        let mismatchFrame = VINCandidateExtractor.candidates(from: [text("VIN " + mismatch)], source: .video(seconds: 1))
        #expect(mismatchFrame.map(\.tier) == [.checksumMismatchNearVIN])
        let validFrame = VINCandidateExtractor.candidates(from: [text(mercedes)], source: .video(seconds: 2))
        #expect(VINCandidateExtractor.merge([mismatchFrame, mismatchFrame, validFrame]).map(\.vin) == [mercedes])
        let swapFrame = VINCandidateExtractor.candidates(from: [text("1HGCMB2633A004352")], source: .video(seconds: 3))
        #expect(VINCandidateExtractor.merge([mismatchFrame, swapFrame]).map(\.vin) == [honda])
        // With no valid tier anywhere the mismatch row stays.
        let onlyMismatch = VINCandidateExtractor.merge([mismatchFrame, mismatchFrame])
        #expect(onlyMismatch.map(\.vin) == [mismatch])
        #expect(onlyMismatch.first?.seenInFrames == 2)
    }

    @Test func degenerateRepeatedCharacterStringsAreRejected() {
        let ones = String(repeating: "1", count: 17), zeros = String(repeating: "0", count: 17)
        #expect(VIN(ones).check == .valid)   // proof the test bites: these pass the check digit
        #expect(VIN(zeros).check == .valid)
        #expect(extract([barcode(ones)]).isEmpty)
        #expect(extract([barcode(zeros)]).isEmpty)
        #expect(extract([text(ones)]).isEmpty)
        #expect(extract([text(zeros)]).isEmpty)
        #expect(extract([text(String(repeating: "Q", count: 17))]).isEmpty)
        #expect(extract([text(String(repeating: "I", count: 17))]).isEmpty)
        #expect(extract([text("0O0Q0O0Q0O0Q0O0Q0")]).isEmpty)
        #expect(extract([text("VIN " + String(repeating: "5", count: 17))]).isEmpty)
        #expect(extract([text("VIN " + String(repeating: "A", count: 17))]).isEmpty)
    }

    @Test func nonASCIITokensAreRejectedBeforeUppercasing() {
        // Each would otherwise uppercase to exactly 17 legal ASCII characters.
        let dotless = "\u{0131}HGCM82633A004352"          // ı -> I -> 1: would map to the Honda VIN
        #expect(dotless.count == 17)
        #expect(VIN.normalise(dotless) == "IHGCM82633A004352")
        #expect(extract([text(dotless)]).isEmpty)
        let sharpS = "1HGCM82633A0043\u{00DF}"            // ß -> SS
        #expect(VIN.normalise(sharpS).count == 17)
        #expect(extract([text("VIN " + sharpS)]).isEmpty)
        let ligature = "1HGCM82633A0043\u{FB01}"          // ﬁ -> FI
        #expect(VIN.normalise(ligature).count == 17)
        #expect(extract([text("VIN " + ligature)]).isEmpty)
        #expect(extract([barcode("I" + dotless)]).isEmpty)
    }

    @Test func mergeCountsEachFrameOnce() {
        let a = VINCandidate(vin: honda, tier: .textValid, source: .video(seconds: 1), confidence: 0.5)
        let aBetter = VINCandidate(vin: honda, tier: .barcodeValid, source: .video(seconds: 1), confidence: nil)
        let b = VINCandidate(vin: honda, tier: .textValid, source: .video(seconds: 2), confidence: 0.7)
        let merged = VINCandidateExtractor.merge([[a, a, aBetter], [b]])
        #expect(merged.count == 1)
        #expect(merged.first?.seenInFrames == 2)
        #expect(merged.first?.tier == .barcodeValid)
    }

    @Test func mergeCountsFramesAndRanksConsensusFirst() {
        let a = VINCandidateExtractor.candidates(from: [text(honda, confidence: 0.99)], source: .video(seconds: 2))
        let b1 = VINCandidateExtractor.candidates(from: [text(mercedes, confidence: 0.5)], source: .video(seconds: 4))
        let b2 = VINCandidateExtractor.candidates(from: [text(mercedes, confidence: 0.6)], source: .video(seconds: 5))
        let b3 = VINCandidateExtractor.candidates(from: [text(mercedes, confidence: 0.4)], source: .video(seconds: 6))
        let merged = VINCandidateExtractor.merge([a, b1, b2, b3])
        #expect(merged.map(\.vin) == [mercedes, honda])
        #expect(merged.map(\.seenInFrames) == [3, 1])
        #expect(merged.first?.source == .video(seconds: 4))
        #expect(merged.first?.confidence == 0.6)
        #expect(VINCandidateExtractor.merge([]).isEmpty)
    }

    @Test func mergeKeepsTierOrderBeforeCount() {
        let barcodeFrame = VINCandidateExtractor.candidates(from: [barcode(mercedes)], source: .video(seconds: 7))
        let swapFrame = VINCandidateExtractor.candidates(from: [text("1HGCMB2633A004352")], source: .video(seconds: 1))
        let merged = VINCandidateExtractor.merge([swapFrame, swapFrame, swapFrame, barcodeFrame])
        #expect(merged.map(\.vin) == [mercedes, honda])
        #expect(merged.map(\.tier) == [.barcodeValid, .textValidAfterOneSwap])

        // The same VIN seen at different tiers keeps its best tier and counts every frame.
        let exactFrame = VINCandidateExtractor.candidates(from: [text(honda)], source: .video(seconds: 3))
        let mixed = VINCandidateExtractor.merge([swapFrame, exactFrame])
        #expect(mixed.count == 1)
        #expect(mixed.first?.tier == .textValid)
        #expect(mixed.first?.seenInFrames == 2)
        #expect(mixed.first?.source == .video(seconds: 3))
    }

    // MARK: Robustness

    @Test func emptyAndGarbageInput() {
        #expect(extract([]).isEmpty)
        #expect(extract([text(""), text("   "), text("!!!---|||"), barcode(""), barcode("\u{0}\u{1}")]).isEmpty)
        #expect(extract([text("VIN"), text("VIN VIN VIN")]).isEmpty)
        #expect(extract([text(String(repeating: "A1 ", count: 5000))]).isEmpty)
        #expect(extract([text(honda)], limit: 0).isEmpty)
        #expect(extract([text(honda)], limit: -3).isEmpty)
    }

    @Test func confusableMappingNeverProducesIOQ() {
        let inputs = [
            text("1HGCM82633AOO4352"), text("IHGCM82633A004352"), text("1HGCM82633A0Q4352"),
            text("1HGCMB2633A0O4352"), text("VIN OIQOIQOIQOIQOIQOI"), text("VIN"), text("QQQQQQQQQQQQQQQQQ", line: 1),
            text("VIN IIIIIIIIIIIIIIIII"), text("VIN 1HGCM82643AOO4352"),
        ]
        let result = extract(inputs, limit: 50)
        #expect(!result.isEmpty)
        for candidate in result {
            #expect(candidate.vin.count == 17)
            #expect(!candidate.vin.contains { "IOQ".contains($0) }, "\(candidate.vin)")
            #expect(candidate.vin.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
        }
    }

    @Test func lowercaseAndUnicodeInput() {
        #expect(extract([text(honda.lowercased())]).map(\.vin) == [honda])
        #expect(extract([text("1HGCM82\u{200B}633A00\u{00AD}4352")]).map(\.vin) == [honda])  // invisibles inside
        #expect(extract([text("\u{1F697}" + honda + "\u{2705}")]).map(\.vin) == [honda])      // emoji around it
        #expect(extract([text("\u{FF11}HGCM82633A004352")]).isEmpty)                         // full-width digit
        #expect(extract([text("1HGCM82633A00435\u{0662}")]).isEmpty)                         // Arabic-Indic digit
    }

    @Test func badgeFlagsAreSeparate() {
        func make(_ tier: VINCandidate.Tier) -> VINCandidate {
            VINCandidate(vin: honda, tier: tier, source: .photo, seenInFrames: 1, confidence: nil)
        }
        #expect(make(.barcodeValid).isBarcode)
        #expect(!make(.barcodeValid).needsVerification && !make(.barcodeValid).checksumMismatch)
        #expect(!make(.textValid).isBarcode && !make(.textValid).needsVerification && !make(.textValid).checksumMismatch)
        for tier in [VINCandidate.Tier.textValidAfterOIQMapping, .textValidAfterOneSwap] {
            #expect(make(tier).needsVerification)
            #expect(!make(tier).checksumMismatch && !make(tier).isBarcode)
        }
        #expect(make(.checksumMismatchNearVIN).checksumMismatch)
        #expect(!make(.checksumMismatchNearVIN).needsVerification && !make(.checksumMismatchNearVIN).isBarcode)
        #expect(make(.textValid).id == honda)
    }

    @Test func normaliseIsUnclampedAndMatchesInit() {
        let long = String(repeating: "a-b ", count: 40)
        #expect(VIN.normalise(long) == String(repeating: "AB", count: 40))
        #expect(VIN(long).value == String(VIN.normalise(long).prefix(64)))
        #expect(VIN.normalise(" 1hgcm\u{200B}-8263 3a004352\n") == honda)
    }

    // MARK: Fix round 2

    /// "GVWR 1814? LB 000123" with ? set so the 17-character join passes the check digit: a word and number
    /// fields from a door-jamb sticker that happen to validate.
    private func stickerFieldsThatValidate() -> String {
        for check in ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "X"] {
            let line = "GVWR 1814\(check) LB 000123"
            if VIN(line).check == .valid { return line }
        }
        Issue.record("no check digit found")
        return ""
    }

    @Test func degenerateSwapResultIsFiltered() {
        let twos = String(repeating: "2", count: 17)
        #expect(VIN(twos).check == .valid)                // proof: 17 twos pass the check digit
        let misread = String(repeating: "2", count: 16) + "Z"
        #expect(VIN(misread).check == .checksumMismatch)  // and the Z->2 swap would produce them
        #expect(!extract([text(misread)], limit: 50).contains { $0.vin == twos })
    }

    @Test func validAlternativeOfAFailingTopReadingIsTier3AndDoesNotBlockSwaps() {
        let top = text("1HGCMB2633A004352", line: 0, confidence: 0.8, rank: 0)       // fails; one swap -> honda
        let alternative = text(mercedes, line: 0, confidence: 0.3, rank: 1)        // passes, but only as an alternative
        let result = extract([top, alternative])
        #expect(result.map(\.vin) == [mercedes, honda])
        #expect(result.map(\.tier) == [.textValidAfterOIQMapping, .textValidAfterOneSwap])
        #expect(result.allSatisfy { $0.needsVerification })
        // An alternative with no line to compare against is uncertain too.
        #expect(extract([text(mercedes, line: nil, rank: 2)]).map(\.tier) == [.textValidAfterOIQMapping])
    }

    @Test func alternativesAreIgnoredWhenTheTopReadingValidates() {
        let result = extract([
            text(honda, line: 0, confidence: 0.6, rank: 0),
            text(mercedes, line: 0, confidence: 0.9, rank: 1),
            text("1HGCMB2633A0042S2", line: 0, rank: 2),
        ])
        #expect(result.map(\.vin) == [honda])
        #expect(result.first?.tier == .textValid)
        // A duplicate alternative of a validated top reading is just deduped.
        #expect(extract([text(honda, rank: 0), text(honda, rank: 1)]).map(\.tier) == [.textValid])
        // Each line's alternatives follow that line's own top reading (line 1's top validates after O/I/Q mapping).
        let otherLine = extract([text(honda, line: 0), text("1HGCM82633AOO4352", line: 1, rank: 0), text(mercedes, line: 1, rank: 1)])
        #expect(otherLine.map(\.vin) == [honda])
    }

    @Test func wordAndNumberJoinAwayFromVINIsTier3() {
        let line = stickerFieldsThatValidate()
        let away = extract([text("MFD BY EXAMPLE", line: 0), text(line, line: 1)])
        #expect(away.map(\.vin) == [VIN.normalise(line)])
        #expect(away.first?.tier == .textValidAfterOIQMapping)
        #expect(away.first?.needsVerification == true)
        // Two lines after VIN is still "away".
        #expect(extract([text("VIN", line: 0), text(line, line: 2)]).first?.tier == .textValidAfterOIQMapping)
    }

    @Test func joinOnOrRightAfterAVINLineIsTextValid() {
        let line = stickerFieldsThatValidate()
        #expect(extract([text("VIN: " + line)]).map(\.tier) == [.textValid])
        #expect(extract([text("VIN", line: 4), text(line, line: 5)]).map(\.tier) == [.textValid])
        // VIN on another alternative of the same line counts as the same line.
        #expect(extract([text("VIN", line: 7, rank: 1), text(line, line: 7, rank: 0)]).map(\.tier) == [.textValid])
    }

    @Test func uncertainValidDoesNotSuppressSwapsOrMismatchButRealOIQDoes() {
        let line = stickerFieldsThatValidate()
        let mismatch = "1HGCM826" + "4" + "3A004352"
        // Uncertain join + a swap-repairable line: both shown.
        let withSwap = extract([text(line, line: 0), text("1HGCMB2633A004352", line: 1)])
        #expect(Set(withSwap.map(\.vin)) == [VIN.normalise(line), honda])
        #expect(withSwap.first { $0.vin == honda }?.tier == .textValidAfterOneSwap)
        // Uncertain alternative + a mismatch near VIN: the tier-5 row stays.
        let withMismatch = extract([text("VIN", line: 0), text(mismatch, line: 1, rank: 0), text(mercedes, line: 1, rank: 1)])
        #expect(withMismatch.map(\.vin) == [mercedes, mismatch])
        #expect(withMismatch.map(\.tier) == [.textValidAfterOIQMapping, .checksumMismatchNearVIN])
        // A genuine O/I/Q-mapped top reading still suppresses both.
        let genuine = extract([text("1HGCM82633AOO4352", line: 0), text("1HGCMB2633A0042S2", line: 3), text("VIN " + mismatch, line: 5)])
        #expect(genuine.map(\.vin) == [honda])
        #expect(genuine.first?.tier == .textValidAfterOIQMapping)
    }

    @Test func mergeRanksUncertainTier3RowsBelowCertainOnesAndByConsensus() {
        let line = stickerFieldsThatValidate()
        let joinFrame = VINCandidateExtractor.candidates(from: [text(line)], source: .video(seconds: 1))
        #expect(joinFrame.map(\.tier) == [.textValidAfterOIQMapping])
        let altFrame = VINCandidateExtractor.candidates(
            from: [text("1HGCMB2633A0O4352", rank: 0), text(honda, rank: 1)], source: .video(seconds: 2))
        #expect(altFrame.first?.vin == honda)
        #expect(altFrame.first?.tier == .textValidAfterOIQMapping)
        let exactFrame = VINCandidateExtractor.candidates(from: [text(mercedes, confidence: 0.2)], source: .video(seconds: 3))
        // Repeated uncertain rows never beat a single certain read; between tier-3 rows, more frames rank first.
        let merged = VINCandidateExtractor.merge([joinFrame, joinFrame, joinFrame, altFrame, altFrame, exactFrame])
        #expect(merged.map(\.vin) == [mercedes, VIN.normalise(line), honda])
        #expect(merged.map(\.seenInFrames) == [1, 3, 2])
        // The same VIN read with certainty in one frame and uncertainly in others becomes certain.
        let upgraded = VINCandidateExtractor.merge([altFrame, VINCandidateExtractor.candidates(from: [text(honda)], source: .photo)])
        #expect(upgraded.map(\.tier) == [.textValid])
        #expect(upgraded.first?.seenInFrames == 2)
    }
}
