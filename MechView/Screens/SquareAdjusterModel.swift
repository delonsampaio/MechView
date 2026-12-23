import Foundation
import ImageIO
import MechViewKit
import Observation
import UIKit

/// Reads stills of the original video for the adjuster.
protocol FrameStripReading: Sendable {
    func thumbnail(original: URL, atSeconds seconds: Double) async throws -> Data
    func frame(original: URL, atSeconds seconds: Double) async throws -> Data
}

/// Keeps the video's extractor, so the strip doesn't open the file again for every cell.
actor VideoFrameStrip: FrameStripReading {
    static let thumbnailEdge: CGFloat = 200
    private var cached: FrameExtractor?

    private func extractor(for original: URL) async throws -> FrameExtractor {
        if let cached, cached.url == original { return cached }
        let made = try await FrameExtractorFactory().extractor(for: original)
        cached = made
        return made
    }

    func thumbnail(original: URL, atSeconds seconds: Double) async throws -> Data {
        var extractor = try await extractor(for: original)
        extractor.longEdgeLimit = Self.thumbnailEdge
        return try await extractor.jpegFrame(atSeconds: seconds)
    }

    func frame(original: URL, atSeconds seconds: Double) async throws -> Data {
        try await extractor(for: original).jpegFrame(atSeconds: seconds)
    }
}

/// The square and the frame while the mechanic adjusts them. Changes nothing until the editor takes them.
@MainActor @Observable
final class SquareAdjusterModel: Identifiable {
    static let step = 0.25
    static let reach = 5.0

    let id: String
    let severity: Severity
    /// The square on screen; `nil` when there is none.
    private(set) var box: [Int]?
    private(set) var photo: Data? {
        didSet { image = photo.flatMap(UIImage.init(data:)) }
    }
    /// `photo` decoded once, not on every redraw of the screen.
    private(set) var image: UIImage?
    /// The stored frame can't be read; a frame picked from the video replaces it.
    private(set) var isPhotoMissing = false
    /// The moments offered in the strip; empty without the original video.
    private(set) var times: [Double] = []
    private(set) var selectedTime: Double
    private(set) var thumbnails: [Double: Data] = [:]
    private(set) var isLoadingFrame = false
    private(set) var errorMessage: String?

    private(set) var boxChanged = false
    var frameChanged: Bool { selectedTime != openingTime }

    @ObservationIgnored private let baseTime: Double
    @ObservationIgnored private let openingTime: Double
    @ObservationIgnored private let openingBox: [Int]?
    @ObservationIgnored private let aiBox: [Int]?
    @ObservationIgnored private let pendingFrame: Data?
    @ObservationIgnored private let photoURL: URL?
    @ObservationIgnored private let runID: UUID
    @ObservationIgnored private let store: any InspectionStore
    @ObservationIgnored private let frames: any FrameStripReading
    @ObservationIgnored private var original: URL?
    @ObservationIgnored private var generation = 0

    /// - Parameters:
    ///   - squareBox: the draft's square (`nil` the AI's, `[]` removed).
    ///   - photoURL: the stored frame on the report, used unless a newer one is picked but not saved.
    init(
        id: String, severity: Severity, squareBox: [Int]?, aiBox: [Int]?, baseTime: Double, currentTime: Double,
        pendingFrame: Data?, photoURL: URL?, runID: UUID, store: any InspectionStore, frames: any FrameStripReading
    ) {
        self.id = id
        self.severity = severity
        self.aiBox = squareBox == nil ? aiBox : nil
        openingBox = squareBox.flatMap { NormalizedBox(array: $0)?.array }
        box = openingBox
        self.baseTime = baseTime
        selectedTime = currentTime
        openingTime = currentTime
        self.pendingFrame = pendingFrame
        self.photoURL = photoURL
        self.runID = runID
        self.store = store
        self.frames = frames
    }

    func load() async {
        guard photo == nil else { return }
        photo = pendingFrame ?? photoURL.flatMap { try? Data(contentsOf: $0) }
        isPhotoMissing = photo == nil
        // The AI's square opens as it is drawn on the report, with its added room.
        if let aiBox, !boxChanged { box = Self.asDrawn(aiBox, on: photo) }
        guard let state = try? await store.state(for: runID), let duration = state.durationSeconds else { return }
        let url = store.url(for: .original(state.originalFileName), run: runID)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        original = url
        let steps = Int(Self.reach / Self.step)
        times = (-steps...steps).map { baseTime + Double($0) * Self.step }.filter { $0 >= 0 && $0 <= duration }
    }

    func setBox(_ new: [Int]) {
        guard new != box else { return }
        box = new
        boxChanged = true
    }

    func addSquare() { setBox(SquareGeometry.newSquare) }

    func removeSquare() {
        guard box != nil else { return }
        box = nil
        boxChanged = true
    }

    func loadThumbnail(_ time: Double) async {
        guard let original, thumbnails[time] == nil else { return }
        thumbnails[time] = try? await frames.thumbnail(original: original, atSeconds: time)
    }

    /// The newest pick wins, however long an older read takes.
    func select(_ time: Double) async {
        guard let original, time != selectedTime || isLoadingFrame || isPhotoMissing else { return }
        generation += 1
        let mine = generation
        isLoadingFrame = true
        errorMessage = nil
        do {
            let data = try await frames.frame(original: original, atSeconds: time)
            guard mine == generation else { return }
            photo = data
            selectedTime = time
            isPhotoMissing = false
        } catch {
            guard mine == generation else { return }
            errorMessage = "Couldn't read that frame. Try another one."
        }
        isLoadingFrame = false
    }

    /// The box with the renderer's added room, in 0...1000 of the photo.
    private static func asDrawn(_ box: [Int], on photo: Data?) -> [Int]? {
        guard let normalized = NormalizedBox(array: box) else { return nil }
        guard let photo, let source = CGImageSourceCreateWithData(photo as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return normalized.array }
        let size = CGSize(width: image.width, height: image.height)
        let rect = ArrowGeometry.outlineRect(for: normalized.pixelRect(in: size), imageSize: size)
        func thousandth(_ value: CGFloat, _ side: CGFloat) -> Int { min(1000, max(0, Int((value / side * 1000).rounded()))) }
        return [
            thousandth(rect.minY, size.height), thousandth(rect.minX, size.width),
            thousandth(rect.maxY, size.height), thousandth(rect.maxX, size.width),
        ]
    }
}
