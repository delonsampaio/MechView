import Foundation
import MechViewKit
import PDFKit
import Testing
import UIKit
@testable import MechView

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func photo(in folder: URL) throws -> URL {
    let image = UIGraphicsImageRenderer(size: CGSize(width: 1080, height: 1920)).image { context in
        UIColor.darkGray.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 1080, height: 1920))
    }
    let url = folder.appendingPathComponent("p.jpg")
    try #require(image.jpegData(compressionQuality: 0.9)).write(to: url)
    return url
}

private func finding(_ id: String, _ severity: Severity) -> ShopFinding {
    ShopFinding(
        id: id, severity: severity, component: "Part \(id)", measurement: nil, summary: "Summary \(id)",
        transcript: "words \(id)", troubleCodes: [])
}

private struct StillFactory: FrameSourceFactory {
    let still: Data

    struct Frames: FrameProviding {
        let still: Data
        var durationSeconds: Double { 10 }
        func jpegFrame(atSeconds: Double) async throws -> Data { still }
    }

    func frames(for originalURL: URL) async throws -> FrameProviding { Frames(still: still) }
}

@MainActor
struct ShopPDFRendererTests {
    @Test func drawsSelectableTextAndPaginatesPhotos() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = try photo(in: folder)
        let document = ShopDocument.make(
            header: ShopHeader(shopName: "Sam's Garage", repairOrder: "10482"), dateText: "Dec 23, 2026",
            vehicle: nil, findings: [finding("a", .red), finding("b", .red), finding("c", .yellow), finding("d", .green)])
        let data = ShopPDFRenderer.render(document, photos: ["a": image, "b": image, "c": image])
        let pdf = try #require(PDFDocument(data: data))
        let text = try #require(pdf.string)
        for expected in ["Inspection report", "Repair order 10482", "Sam's Garage", "not an estimate", "URGENT",
                         "Part a", "Part c", "words b", "Part d: Summary d", "Page 1 of ", "Page 2 of "] {
            #expect(text.contains(expected), "\(expected)")
        }
        #expect(pdf.pageCount >= 2)
        let page = try #require(pdf.page(at: 0)).bounds(for: .mediaBox)
        #expect(page.size == CGSize(width: 612, height: 792))
        #expect(data.count < 1_500_000, "Photos are shrunk")
    }
}

@MainActor
struct SharePDFViewModelTests {
    private func rig() async throws -> (FileInspectionStore, UUID, URL, UserDefaults) {
        let folder = try temporaryFolder()
        let store = FileInspectionStore(root: folder.appendingPathComponent("Inspections"))
        let source = folder.appendingPathComponent("a.mov")
        try Data([1]).write(to: source)
        let run = try await store.createRun(copying: source, durationSeconds: 10)
        let defaults = try #require(UserDefaults(suiteName: "pdf-\(UUID().uuidString)"))
        return (store, run.id, folder, defaults)
    }

    private func model(_ store: FileInspectionStore, _ run: UUID, _ defaults: UserDefaults) -> SharePDFViewModel {
        SharePDFViewModel(
            runID: run, store: store, cards: [], vehicle: nil, date: Date(timeIntervalSince1970: 0), defaults: defaults)
    }

    @Test func closingKeepsWhatWasTypedAndAnOldReportKeepsItsNames() async throws {
        let (store, run, folder, defaults) = try await rig()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = model(store, run, defaults)
        await first.load()
        first.repairOrder = "77"
        first.odometer = "100"
        first.technician = "Ana"
        await first.save()

        defaults.set("Ben", forKey: "share.technician")
        let again = model(store, run, defaults)
        await again.load()
        #expect([again.repairOrder, again.odometer, again.technician] == ["77", "100", "Ana"])
        _ = await again.makePDF()
        #expect(defaults.string(forKey: "share.technician") == "Ben", "Re-sharing an old report changes no default")
    }

    @Test func mileagesAreOfferedButNeverFilledIn() async throws {
        let (store, run, folder, defaults) = try await rig()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await store.update(run) { $0.spokenOdometer = "88,120 miles" }
        let sheet = model(store, run, defaults)
        await sheet.load()
        #expect(sheet.odometer.isEmpty)
        #expect(sheet.suggestions.map(\.value) == ["88,120 miles"])

        _ = try await store.update(run) { $0.shownOdometer = "88120 miles" }
        await sheet.load()
        #expect(sheet.suggestions.map(\.label) == ["Use 88120 miles, seen on the dashboard"], "Same digits: one offer")

        _ = try await store.update(run) { $0.shownOdometer = "86120" }
        await sheet.load()
        #expect(sheet.suggestions.map(\.value) == ["86120", "88,120 miles"], "A disagreement shows both")
        sheet.use(sheet.suggestions[1])
        #expect(sheet.odometer == "88,120 miles")
        #expect(sheet.suggestions.isEmpty)
    }

    @Test func theDashboardStillGoesInThePDFUnlessTurnedOff() async throws {
        let (store, run, folder, defaults) = try await rig()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await store.update(run) { $0.odometerSeconds = 4 }
        let still = try Data(contentsOf: photo(in: folder))
        let factory = StillFactory(still: still)
        func sheet() -> SharePDFViewModel {
            SharePDFViewModel(
                runID: run, store: store, cards: [], vehicle: nil, date: Date(timeIntervalSince1970: 0),
                defaults: defaults, frames: factory)
        }
        let first = sheet()
        await first.load()
        #expect(first.odometerPhoto == still)
        #expect(first.includesOdometerPhoto)
        let url = try #require(await first.makePDF())
        #expect(PDFDocument(url: url)?.string?.contains("Dashboard, from the walkaround video") == true)

        first.includesOdometerPhoto = false
        await first.save()
        let again = sheet()
        await again.load()
        #expect(!again.includesOdometerPhoto)
        let without = try #require(await again.makePDF())
        #expect(PDFDocument(url: without)?.string?.contains("Dashboard") == false)
    }

    @Test func namesAreRememberedAndJobNumbersBelongToTheReport() async throws {
        let (store, run, folder, defaults) = try await rig()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = model(store, run, defaults)
        await first.load()
        first.shopName = "Sam's Garage"
        first.technician = "Sam"
        first.repairOrder = "10482/A"
        first.odometer = "88120"
        let url = try #require(await first.makePDF())
        #expect(url.lastPathComponent == "Inspection RO 10482-A.pdf")
        #expect(FileManager.default.fileExists(atPath: url.path))

        let again = model(store, run, defaults)
        await again.load()
        #expect([again.shopName, again.technician, again.repairOrder, again.odometer]
            == ["Sam's Garage", "Sam", "10482/A", "88120"])

        let other = try await store.createRun(
            copying: folder.appendingPathComponent("a.mov"), durationSeconds: 10)
        let next = model(store, other.id, defaults)
        await next.load()
        #expect(next.shopName == "Sam's Garage")
        #expect(next.repairOrder.isEmpty && next.odometer.isEmpty)
    }
}
