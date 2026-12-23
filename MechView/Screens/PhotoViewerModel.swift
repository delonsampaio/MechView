import Foundation
import MechViewKit
import Observation

/// Decides which picture each page of the photo viewer shows: the stored photo at once, then a full-size
/// re-read of the same moment from the original video for the page on screen. Nothing is written to disk.
@MainActor @Observable
final class PhotoViewerModel {
    /// The findings with a photo, in report order.
    let items: [ReportCard]
    /// The page on screen. Leaving a page drops its full-size frame (about 33 MB decoded for 4K).
    var selection: String {
        didSet { if selection != oldValue { sharp = nil } }
    }
    var arrowOn = true

    private struct Sharp {
        let id: String
        let plain: Data
        let marked: Data?
    }
    private var sharp: Sharp?

    @ObservationIgnored private let originalURL: @Sendable () async -> URL?
    @ObservationIgnored private let frames: any SharpFrameReading
    @ObservationIgnored private let annotator: any Annotating

    init(
        sections: [ReportSection], startID: String, originalURL: @escaping @Sendable () async -> URL?,
        frames: any SharpFrameReading, annotator: any Annotating
    ) {
        items = sections.flatMap(\.cards).filter { $0.imageURL != nil }
        selection = startID
        self.originalURL = originalURL
        self.frames = frames
        self.annotator = annotator
    }

    var current: ReportCard? { items.first { $0.id == selection } }

    var counter: String {
        let index = items.firstIndex { $0.id == selection } ?? 0
        return "\(index + 1) of \(items.count)"
    }

    func canToggleArrow(_ card: ReportCard) -> Bool {
        card.hasArrow && card.rawURL != nil && card.annotatedURL != nil
    }

    func storedURL(for card: ReportCard) -> URL? {
        guard canToggleArrow(card) else { return card.imageURL }
        return arrowOn ? card.annotatedURL : card.rawURL
    }

    /// The full-size picture for `id`, when it has arrived.
    func sharpData(for id: String) -> Data? {
        guard let sharp, sharp.id == id else { return nil }
        guard let marked = sharp.marked else { return sharp.plain }
        return arrowOn || !(current.map(canToggleArrow) ?? false) ? marked : sharp.plain
    }

    /// Reads the current page's moment at full size. Any failure leaves the stored photo, silently.
    func loadSharp() async {
        guard let card = current, sharp?.id != card.id, let timestamp = card.timestamp else { return }
        // A stored arrow can only be redrawn with its box; without it the sharp frame would lose the arrow.
        let needsArrow = card.hasArrow && card.annotatedURL != nil
        guard !needsArrow || card.box != nil else { return }
        guard let original = await originalURL() else { return }
        do {
            let plain = try await frames.sharpFrame(original: original, atSeconds: timestamp)
            let marked = needsArrow
                ? try await annotator.annotate(
                    frameJPEG: plain, box: card.box, severity: card.severity, exact: card.isExactBox) : nil
            guard selection == card.id, !Task.isCancelled else { return }
            sharp = Sharp(id: card.id, plain: plain, marked: marked)
        } catch {}
    }
}
