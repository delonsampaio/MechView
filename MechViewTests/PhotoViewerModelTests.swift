import Foundation
import MechViewKit
import Testing
@testable import MechView

/// Records reads and can run a step (such as a swipe) while a read is "in flight".
private final class FakeSharpReader: SharpFrameReading, @unchecked Sendable {
    var times: [Double] = []
    var fails = false
    var during: (@Sendable () async -> Void)?

    func sharpFrame(original: URL, atSeconds seconds: Double) async throws -> Data {
        times.append(seconds)
        await during?()
        if fails { throw MediaError.jpegEncodingFailed }
        return Data("sharp".utf8)
    }
}

/// Appends the box and severity, so a test can see what was drawn.
private struct FakeAnnotator: Annotating {
    func annotate(frameJPEG: Data, box: NormalizedBox?, severity: Severity) async throws -> Data {
        frameJPEG + Data("+\(box?.array ?? [])\(severity.rawValue)".utf8)
    }

    func annotate(frameJPEG: Data, box: NormalizedBox?, severity: Severity, exact: Bool) async throws -> Data {
        let plain = try await annotate(frameJPEG: frameJPEG, box: box, severity: severity)
        return exact ? plain + Data("!exact".utf8) : plain
    }
}

@MainActor
struct PhotoViewerModelTests {
    private let reader = FakeSharpReader()

    private func card(
        _ id: String, _ severity: Severity, hasArrow: Bool = true, photo: Bool = true, timestamp: Double? = 3
    ) -> ReportCard {
        let raw = photo ? URL(fileURLWithPath: "/run/frames/\(id).jpg") : nil
        let annotated = photo ? URL(fileURLWithPath: "/run/annotated/\(id).jpg") : nil
        return ReportCard(
            id: id, severity: severity, component: "Part \(id)", measuredValue: nil, customerSummary: "",
            transcript: "", hasArrow: hasArrow, imageURL: annotated, rawURL: raw, annotatedURL: annotated,
            box: hasArrow ? NormalizedBox(array: [100, 200, 300, 400]) : nil, timestamp: timestamp)
    }

    private func model(
        _ cards: [ReportCard], start: String = "f1", original: URL? = URL(fileURLWithPath: "/run/original.mov")
    ) -> PhotoViewerModel {
        let sections = Severity.allCases.compactMap { severity in
            let matching = cards.filter { $0.severity == severity }
            return matching.isEmpty ? nil : ReportSection(severity: severity, cards: matching)
        }
        return PhotoViewerModel(
            sections: sections, startID: start, originalURL: { original },
            frames: reader, annotator: FakeAnnotator())
    }

    @Test func itemsFollowReportOrderAndSkipMissingPhotos() {
        let model = model([card("f3", .green), card("f1", .red), card("f2", .yellow, photo: false)], start: "f3")
        #expect(model.items.map(\.id) == ["f1", "f3"])
        #expect(model.counter == "2 of 2")
    }

    @Test func theArrowStartsOnAndSwapsTheStoredPhoto() {
        let card = card("f1", .red)
        let model = model([card])
        #expect(model.arrowOn)
        #expect(model.storedURL(for: card) == card.annotatedURL)
        model.arrowOn = false
        #expect(model.storedURL(for: card) == card.rawURL)
    }

    @Test func noToggleWithoutAnArrow() {
        let plain = card("f1", .red, hasArrow: false)
        let model = model([plain])
        #expect(!model.canToggleArrow(plain))
        model.arrowOn = false
        #expect(model.storedURL(for: plain) == plain.imageURL)
        #expect(model.canToggleArrow(card("f2", .red)))
    }

    @Test func theSharpFrameGetsTheArrowRedrawn() async {
        let model = model([card("f1", .yellow)])
        await model.loadSharp()
        #expect(model.sharpData(for: "f1") == Data("sharp+[100, 200, 300, 400]yellow".utf8))
        model.arrowOn = false
        #expect(model.sharpData(for: "f1") == Data("sharp".utf8))
        await model.loadSharp()
        #expect(reader.times == [3])
    }

    @Test func theViewerPassesExactnessToTheRedraw() async {
        var exact = card("f1", .yellow)
        exact.isExactBox = true
        let model = model([exact])
        await model.loadSharp()
        #expect(model.sharpData(for: "f1") == Data("sharp+[100, 200, 300, 400]yellow!exact".utf8))
    }

    @Test func aFrameThatArrivesAfterSwipingAwayIsDropped() async {
        let model = model([card("f1", .red), card("f2", .red)])
        reader.during = { await MainActor.run { model.selection = "f2" } }
        await model.loadSharp()
        #expect(model.sharpData(for: "f1") == nil)
        #expect(model.sharpData(for: "f2") == nil)
    }

    @Test func onlyTheSelectedPageKeepsASharpFrame() async {
        let model = model([card("f1", .red), card("f2", .red)])
        await model.loadSharp()
        model.selection = "f2"
        #expect(model.sharpData(for: "f1") == nil)
        await model.loadSharp()
        #expect(model.sharpData(for: "f2") != nil)
        #expect(model.sharpData(for: "f1") == nil)
    }

    @Test func aFailedOrImpossibleReadKeepsTheStoredPhoto() async {
        let noTime = model([card("f1", .red, timestamp: nil)])
        await noTime.loadSharp()
        let noVideo = model([card("f1", .red)], original: nil)
        await noVideo.loadSharp()
        #expect(reader.times.isEmpty)
        reader.fails = true
        let failing = model([card("f1", .red)])
        await failing.loadSharp()
        for model in [noTime, noVideo, failing] {
            #expect(model.sharpData(for: "f1") == nil)
        }
    }
}

@MainActor
struct LatestOnlyTests {
    /// A decode cannot be stopped midway, so one finishing after its task was cancelled must not be shown.
    @Test func aResultThatArrivesAfterItsTaskWasCancelledIsDropped() async {
        var got: [Int] = []
        let stale = Task { await LatestOnly.apply({ 1 }, to: { got.append($0) }) }
        stale.cancel()
        await stale.value
        await LatestOnly.apply({ 2 }, to: { got.append($0) })
        #expect(got == [2])
    }
}
