import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import MechViewKit
import Testing
import UIKit
@testable import MechView

/// Runs the REAL Vision framework on generated images (no mocks). Recognised text is never printed.
@Suite(.serialized)
struct VisionVINReaderTests {
    static let vin = "1HGCM82633A004352"

    /// The simulator has no Vision barcode runtime: every `DetectBarcodesRequest` (any symbology, or none set)
    /// throws `operationFailed("Failed to create barcode detector.")`. The same generated images decode on
    /// macOS Vision (verified for Code 128, PDF417 and QR with a VIN and a non-VIN payload), so these tests
    /// are for a real device. Code 39 and Data Matrix have no CoreImage generator: verified on the owner's phone.
    static let simulatorBarcodeRuntime: Comment =
        "simulator Vision runtime unavailable: operationFailed(\"Failed to create barcode detector.\")"

    // MARK: - Image generators

    /// Black monospaced text on white, big enough that Vision does not need to guess.
    static func textImage(_ lines: [String], size: CGSize = CGSize(width: 1800, height: 480)) -> CGImage {
        let renderer = UIGraphicsImageRenderer(size: size, format: .init(for: .init(displayScale: 1)))
        let image = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let font = UIFont.monospacedSystemFont(ofSize: 96, weight: .bold)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 40, y: 60 + CGFloat(index) * 170), withAttributes: attributes)
            }
        }
        return image.cgImage!
    }

    static func blankImage() -> CGImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 600), format: .init(for: .init(displayScale: 1)))
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        }.cgImage!
    }

    enum Symbology: String, CaseIterable, Sendable {
        case code128, pdf417, qr
    }

    /// A barcode with a white quiet zone, upscaled by whole-number nearest-neighbour steps (no blur).
    static func barcodeImage(_ payload: String, symbology: Symbology) -> CGImage {
        let data = Data(payload.utf8)
        let raw: CIImage
        var scale: CGFloat
        switch symbology {
        case .code128:
            let filter = CIFilter.code128BarcodeGenerator()
            filter.message = data
            filter.quietSpace = 10
            raw = filter.outputImage!
            scale = 6
        case .pdf417:
            let filter = CIFilter.pdf417BarcodeGenerator()
            filter.message = data
            raw = filter.outputImage!
            scale = 6
        case .qr:
            let filter = CIFilter.qrCodeGenerator()
            filter.message = data
            filter.correctionLevel = "M"
            raw = filter.outputImage!
            scale = 12
        }
        let upscaled = raw.samplingNearest().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        // White quiet zone around the symbol, whatever the generator added itself.
        let margin: CGFloat = 80
        let extent = upscaled.extent
        let canvas = CGRect(x: 0, y: 0, width: extent.width + 2 * margin, height: extent.height + 2 * margin)
        let background = CIImage(color: .white).cropped(to: canvas)
        let composed = upscaled
            .transformed(by: CGAffineTransform(translationX: margin - extent.minX, y: margin - extent.minY))
            .composited(over: background)
        let context = CIContext(options: [.useSoftwareRenderer: true])
        return context.createCGImage(composed, from: canvas)!
    }

    static func rotated180(_ image: CGImage) -> CGImage {
        let size = CGSize(width: image.width, height: image.height)
        let renderer = UIGraphicsImageRenderer(size: size, format: .init(for: .init(displayScale: 1)))
        return renderer.image { context in
            let cg = context.cgContext
            cg.translateBy(x: size.width, y: size.height)
            cg.rotate(by: .pi)
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }.cgImage!
    }

    // MARK: - Helpers

    let reader = VisionVINReader()

    func candidates(_ items: [RecognizedItem]) -> [VINCandidate] {
        VINCandidateExtractor.candidates(from: items, source: .photo)
    }

    // MARK: - Text

    @Test func readsALargeMonospacedVINLine() async throws {
        let items = try await reader.readItems(in: Self.textImage([Self.vin]), orientation: .up)
        #expect(items.contains { $0.kind == .text })
        #expect(candidates(items).contains { $0.vin == Self.vin })
    }

    @Test func textItemsCarryConfidenceAndAReadingOrderIndex() async throws {
        let items = try await reader.readItems(in: Self.textImage(["VIN", Self.vin]), orientation: .up)
        let text = items.filter { $0.kind == .text }
        #expect(!text.isEmpty)
        #expect(text.allSatisfy { $0.lineIndex != nil && $0.confidence != nil })
    }

    @Test func aBlankImageYieldsNoItems() async throws {
        let items = try await reader.readItems(in: Self.blankImage(), orientation: .up)
        #expect(items.isEmpty)
    }

    @Test func anUpsideDownImageIsReadWithOrientationDown() async throws {
        let upsideDown = Self.rotated180(Self.textImage([Self.vin]))
        let items = try await reader.readItems(in: upsideDown, orientation: .down)
        #expect(candidates(items).contains { $0.vin == Self.vin })
    }

    // MARK: - Barcodes

    @Test(.disabled(Self.simulatorBarcodeRuntime), arguments: Symbology.allCases)
    func readsAVINBarcode(symbology: Symbology) async throws {
        let items = try await reader.readItems(in: Self.barcodeImage(Self.vin, symbology: symbology), orientation: .up)
        #expect(items.contains { $0.kind == .barcode && $0.text == Self.vin })
        let found = candidates(items)
        #expect(found.contains { $0.vin == Self.vin && $0.tier == .barcodeValid })
    }

    @Test(.disabled(Self.simulatorBarcodeRuntime))
    func aNonVINBarcodeYieldsAnItemButNoCandidate() async throws {
        let image = Self.barcodeImage("PART-4471-ZX-9", symbology: .code128)
        let items = try await reader.readItems(in: image, orientation: .up)
        #expect(items.contains { $0.kind == .barcode })
        #expect(candidates(items).isEmpty)
    }

    // MARK: - Cancellation

    @Test func aCancelledTaskThrowsCancellationError() async throws {
        let image = Self.textImage([Self.vin])
        let reader = self.reader
        let task = Task { try await reader.readItems(in: image, orientation: .up) }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }
}
