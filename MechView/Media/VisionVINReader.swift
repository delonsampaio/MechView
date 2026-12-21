import CoreGraphics
import Foundation
import ImageIO
import MechViewKit
import OSLog
import Vision

/// Reads barcodes and text from one image so `VINCandidateExtractor` can look for a VIN.
/// What it returns lives in memory only: it is never logged, persisted or put in an error.
protocol VINReading: Sendable {
    func readItems(in image: CGImage, orientation: CGImagePropertyOrientation) async throws -> [RecognizedItem]
}

/// On-device Vision (iOS 18 Swift-native requests). One pass over the image runs both the barcode and the
/// text request, off the main actor.
struct VisionVINReader: VINReading {
    /// How many alternative readings of each text line are passed on.
    static let candidatesPerLine = 3
    /// Ignore text shorter than this fraction of the image height (a VIN line is far larger).
    static let minimumTextHeightFraction: Float = 0.015

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "MechView", category: "VINReader")

    static let symbologies: [BarcodeSymbology] = [.code39, .code39FullASCII, .code128, .dataMatrix, .pdf417, .qr]

    static func makeBarcodeRequest() -> DetectBarcodesRequest {
        var request = DetectBarcodesRequest()
        request.symbologies = symbologies
        return request
    }

    static func makeTextRequest() -> RecognizeTextRequest {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Language correction would "fix" a VIN into a dictionary word.
        request.usesLanguageCorrection = false
        request.recognitionLanguages = [Locale.Language(identifier: "en-US")]
        request.minimumTextHeightFraction = minimumTextHeightFraction
        return request
    }

    @concurrent
    func readItems(in image: CGImage, orientation: CGImagePropertyOrientation) async throws -> [RecognizedItem] {
        try Task.checkCancellation()
        let handler = ImageRequestHandler(image, orientation: orientation)
        let barcodes: [BarcodeObservation]
        let lines: [RecognizedTextObservation]
        do {
            (barcodes, lines) = try await handler.perform(Self.makeBarcodeRequest(), Self.makeTextRequest())
        } catch {
            // A cancelled scan is a cancellation, not a Vision failure.
            try Task.checkCancellation()
            // The barcode detector can be missing where the text recognizer works (the iOS simulator has no
            // barcode runtime). One failed request fails the whole pass, so retry the text alone: a broken
            // barcode detector must not cost the mechanic the OCR read. If the text request fails too, throw.
            barcodes = []
            // A constant message only: no error text, payload, recognized text or image data. It exists so a
            // silent downgrade to text-only on a real phone is visible in Console.
            Self.log.fault("Barcode detector unavailable; reading text only.")
            do {
                lines = try await handler.perform(Self.makeTextRequest())
            } catch {
                // A cancellation that arrives during the retry is still a cancellation.
                try Task.checkCancellation()
                throw error
            }
        }
        try Task.checkCancellation()
        return Self.items(barcodes: barcodes, lines: lines)
    }

    /// `lineIndex` is the position in Vision's observation order, which is typically top-to-bottom but not
    /// guaranteed; the extractor only uses it to look at the previous line.
    private static func items(barcodes: [BarcodeObservation], lines: [RecognizedTextObservation]) -> [RecognizedItem] {
        var items: [RecognizedItem] = []
        for barcode in barcodes {
            guard let payload = barcode.payloadString, !payload.isEmpty else { continue }
            items.append(RecognizedItem(kind: .barcode, text: payload, confidence: barcode.confidence, lineIndex: nil))
        }
        for (index, line) in lines.enumerated() {
            // alternativeRank = position in topCandidates (0 = Vision's best reading), so the extractor can tell a
            // lower-confidence alternative from the line's best reading.
            for (rank, candidate) in line.topCandidates(candidatesPerLine).enumerated() {
                items.append(RecognizedItem(
                    kind: .text, text: candidate.string, confidence: candidate.confidence, lineIndex: index,
                    alternativeRank: rank))
            }
        }
        return items
    }
}
