import AVFoundation
import Foundation
import MechViewKit
import Observation
import PhotosUI
import SwiftUI
import UIKit

/// Whether the camera can be used for a VIN photo.
enum CameraAccess: Sendable, Equatable {
    /// A camera exists and the user allowed it.
    case available
    /// A camera exists and the user has not been asked yet.
    case notDetermined
    /// No camera (the simulator, some iPads).
    case notAvailable
    case denied
    /// Blocked by Screen Time or a device profile.
    case restricted
}

protocol CameraAccessChecking: Sendable {
    func current() -> CameraAccess
    /// Shows the system prompt (only meaningful when `current()` is `.notDetermined`).
    func requestAccess() async -> Bool
}

/// The real camera permission. Availability comes from `AVCaptureDevice` (callable off the main actor); the
/// sheet still checks `UIImagePickerController.isSourceTypeAvailable(.camera)` before presenting.
struct SystemCameraAccess: CameraAccessChecking {
    func current() -> CameraAccess {
        guard AVCaptureDevice.default(for: .video) != nil else { return .notAvailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .available
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }
}

/// Finds VIN candidates in a photo (picked or taken) or in the run's original walkaround video. The image,
/// frames and recognized text stay in memory: nothing is written, logged or put in an error. Only the VIN the
/// mechanic picks leaves this model (as a string for the VIN field; the existing look-up saves it).
///
/// Like `VehicleViewModel`, every action sets a busy phase synchronously, before its first `await`, so a second
/// action while busy is ignored; the work runs in a task this model owns; and every published result or progress
/// report is checked against a generation counter, so nothing that finishes after `cancel()` or `reset()` can
/// overwrite `.idle`.
@MainActor @Observable
final class VINScanViewModel {
    enum Phase: Equatable {
        case idle
        /// Loading or reading a photo.
        case reading
        /// Reading frames of the original video.
        case searchingVideo(done: Int, total: Int)
        case results
        case noResult
        /// Plain text only: never a path, recognized text or a system error message.
        case failed(String)
    }

    nonisolated static let noResultText = "Couldn't read a VIN. The door-jamb sticker works best: take a close photo, or type it."
    nonisolated static let checkCharactersNote = "Check these characters against the car before you look it up."
    nonisolated static let checksumNote = "The check digit doesn't match: confirm this VIN manually."

    nonisolated static let unreadablePhotoText = "This photo couldn't be opened. Try another photo, or type the VIN."
    nonisolated static let photoNotLoadedText = "The photo couldn't be loaded. Try again, pick another photo, or type the VIN."
    nonisolated static let readFailedText = "The photo couldn't be read. Try again, take a closer photo, or type the VIN."
    nonisolated static let noPictureText = "This video has no picture to search. Take a photo of the VIN, or type it."
    nonisolated static let videoFailedText = "The video couldn't be searched. Take a photo of the VIN, or type it."

    private(set) var phase: Phase = .idle
    private(set) var candidates: [VINCandidate] = []
    private(set) var cameraAccess: CameraAccess
    /// Shown under the VIN field after picking a candidate that needs checking. The sheet clears it when the
    /// field text changes or a look-up starts; a new scan leaves it alone, `reset()` clears it.
    var verifyNote: String?

    @ObservationIgnored private let reader: any VINReading
    @ObservationIgnored private let videoFinder: any VideoVINFinding
    @ObservationIgnored private let camera: any CameraAccessChecking
    /// Must be the run's `RunFile.original` video (full resolution, upright via its transform), never
    /// `compressed.mp4`: the compressed copy is 720p and loses the small print on a VIN plate.
    @ObservationIgnored private let originalVideoURL: URL?
    @ObservationIgnored private let videoDurationSeconds: Double?
    /// The scan in flight. Owned here so it outlives the caller's task; only `cancel()`/`reset()` stop it.
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Bumped by every action that starts work and by `cancel()`/`reset()`; a result or progress report from an
    /// older generation is dropped.
    @ObservationIgnored private var generation = 0
    /// The camera prompt in flight, so two taps ask once.
    @ObservationIgnored private var cameraRequest: Task<Bool, Never>?

    /// - Parameter originalVideoURL: the run's `RunFile.original` file, never `compressed.mp4`.
    init(
        reader: any VINReading, videoFinder: any VideoVINFinding, camera: any CameraAccessChecking,
        originalVideoURL: URL?, videoDurationSeconds: Double?
    ) {
        self.reader = reader
        self.videoFinder = videoFinder
        self.camera = camera
        self.originalVideoURL = originalVideoURL
        self.videoDurationSeconds = videoDurationSeconds
        self.cameraAccess = camera.current()
    }

    // MARK: Derived state

    var isBusy: Bool {
        switch phase {
        case .reading, .searchingVideo: true
        case .idle, .results, .noResult, .failed: false
        }
    }

    /// The run has its original video on disk with a usable duration.
    var canFindInVideo: Bool {
        guard let url = originalVideoURL, let seconds = videoDurationSeconds, seconds.isFinite, seconds > 0
        else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    // MARK: Photo

    /// Reads a photo given as encoded bytes (JPEG, HEIC...). Decoding runs off the main actor.
    func scan(data: Data) async {
        await scan(loading: { data })
    }

    /// Reads a camera photo (never re-encoded or written anywhere).
    func scan(camera image: UIImage) async {
        guard begin(.reading) else { return }
        let reader = reader
        await perform(failureText: Self.photoFailureText) {
            let loaded = try await VINPhotoLoader.prepareOffMain(image)
            let items = try await reader.readItems(in: loaded.image, orientation: loaded.orientation)
            return VINCandidateExtractor.candidates(from: items, source: .photo)
        }
    }

    /// Loads the picked photo inside the owned task (so an iCloud download shows `.reading` and can be
    /// cancelled), then reads it.
    func scan(pickerItem: PhotosPickerItem) async {
        await scan(loading: { try await pickerItem.loadTransferable(type: Data.self) })
    }

    /// The photo path with its bytes coming from `load` (picker items; tests pass a closure).
    func scan(loading load: @escaping @Sendable () async throws -> Data?) async {
        guard begin(.reading) else { return }
        let reader = reader
        await perform(failureText: Self.photoFailureText) {
            let data: Data?
            do {
                data = try await load()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ScanFailure.photoNotLoaded
            }
            guard let data else { throw ScanFailure.photoNotLoaded }
            try Task.checkCancellation()
            let loaded = try await VINPhotoLoader.loadOffMain(data)
            let items = try await reader.readItems(in: loaded.image, orientation: loaded.orientation)
            return VINCandidateExtractor.candidates(from: items, source: .photo)
        }
    }

    // MARK: Video

    /// Reads frames of the original video, publishing `(done, total)` progress.
    func findInVideo() async {
        guard canFindInVideo, let url = originalVideoURL, let seconds = videoDurationSeconds else { return }
        guard begin(.searchingVideo(done: 0, total: 0)) else { return }
        let mine = generation
        let finder = videoFinder
        let progress: @Sendable (Int, Int) -> Void = { [weak self] done, total in
            Task { @MainActor in self?.report(done: done, total: total, generation: mine) }
        }
        await perform(failureText: Self.videoFailureText) {
            try await finder.find(in: url, durationSeconds: seconds, progress: progress)
        }
    }

    // MARK: Automatic search and the report's vehicle card

    nonisolated static let searchingLineText = "Searching the video for a VIN\u{2026}"
    nonisolated static let foundLineText = "VIN found in video. Tap to review."
    nonisolated static let needsCheckingLineText = "A VIN was found in the video but needs checking. Tap to review."
    nonisolated static let loadedLineText = "VIN read from the video. Check it against the car."

    /// What the report's vehicle card says about the search.
    enum CardLine: Equatable {
        case searching
        /// Results to review: two clean VINs, or a clean one that is about to be loaded.
        case found
        /// Only reads that need checking (swapped letters, or a check digit that does not match).
        case needsChecking
        /// The one clean VIN was put in the vehicle card and looked up.
        case loadedFromVideo
    }

    /// The VIN the search loaded into the vehicle card by itself, if it did. In memory only.
    private(set) var autoLoadedVIN: String?
    @ObservationIgnored private var photoVINTaken = false

    /// `nil` when there is nothing to say: no search, no result, or a failure. The line says "in video", so only
    /// candidates read from the video count (a photo scan's results are not announced on the card).
    var cardLine: CardLine? {
        switch phase {
        case .searchingVideo: return .searching
        case .results:
            // Still said after the list is dismissed.
            if autoLoadedVIN != nil { return .loadedFromVideo }
            let video = candidates.filter { $0.source.isVideo }
            guard !video.isEmpty else { return nil }
            return video.contains(where: { $0.isLoadable }) ? .found : .needsChecking
        case .idle, .reading, .noResult, .failed: return nil
        }
    }

    /// The one VIN to load by itself: the video gave exactly one VIN that passes its check digit as read (a
    /// barcode, text with no letter changes, or text where only O, I or Q became a digit and the model-year
    /// character is possible), and no other read that is not a plain check-digit guess
    /// disagrees with it. Two clean VINs, or a clean one beside a swapped read, are left to the mechanic.
    private var cleanVideoVIN: String? { cleanVIN(fromVideo: true) }

    private func cleanVIN(fromVideo: Bool) -> String? {
        guard phase == .results else { return nil }
        let reads = candidates.filter { $0.source.isVideo == fromVideo && $0.tier != .checksumMismatchNearVIN }
        let clean = Set(reads.filter { $0.isLoadable }.map(\.vin))
        guard clean.count == 1, Set(reads.map(\.vin)) == clean else { return nil }
        return clean.first
    }

    /// Hands out the clean VIN once, for the report to put in the vehicle card and look up. Remembers it so
    /// the card can say where the VIN came from.
    func takeVINToLoad() -> String? {
        guard autoLoadedVIN == nil, let vin = cleanVideoVIN else { return nil }
        autoLoadedVIN = vin
        return vin
    }

    /// The same rule for a photo the mechanic just took or picked. Handed out once per scan.
    func takePhotoVINToLoad() -> String? {
        guard !photoVINTaken, let vin = cleanVIN(fromVideo: false) else { return nil }
        photoVINTaken = true
        return vin
    }

    /// Whether a report that just opened starts the automatic search: only a run that just finished, once its
    /// report has loaded, and not when the screen's task was cancelled (the mechanic already left).
    nonisolated static func shouldSearchAutomatically(fresh: Bool, reportLoaded: Bool, cancelled: Bool) -> Bool {
        fresh && reportLoaded && !cancelled
    }

    /// The search that starts by itself when a finished run's report opens. Runs only for an untouched model
    /// (nothing running, no results to replace), a run without a saved VIN, and a run with its original video.
    /// It only searches; the report decides whether to load a clean result (`takeVINToLoad`).
    func searchVideoAutomatically(hasSavedVIN: Bool) async {
        guard !hasSavedVIN, phase == .idle, candidates.isEmpty, canFindInVideo else { return }
        await findInVideo()
    }

    // MARK: Camera

    /// `true` when the camera may be presented now. Asks the system once when the user was never asked;
    /// never asks when there is no camera or access is denied or restricted.
    func requestCameraIfNeeded() async -> Bool {
        // A joining caller gets the same answer as the one who asked: granted AND now usable.
        if let cameraRequest { return await cameraRequest.value }
        cameraAccess = camera.current()
        switch cameraAccess {
        case .available:
            return true
        case .notAvailable, .denied, .restricted:
            return false
        case .notDetermined:
            let camera = camera
            let request = Task { @MainActor [weak self] in
                let granted = await camera.requestAccess()
                guard let self else { return false }
                self.cameraAccess = camera.current()
                return granted && self.cameraAccess == .available
            }
            cameraRequest = request
            let usable = await request.value
            cameraRequest = nil
            return usable
        }
    }

    /// Re-reads the camera permission (e.g. after returning from Settings).
    func refreshCameraAccess() {
        cameraAccess = camera.current()
    }

    // MARK: Control

    /// Stops the scan in flight; nothing it finds afterwards is shown.
    func cancel() {
        work?.cancel()
        work = nil
        generation += 1
        if isBusy { phase = .idle }
    }

    /// The report has its car, so there is nothing left to choose from. What was loaded is remembered.
    func dismissCandidates() {
        candidates = []
        verifyNote = nil
    }

    /// Back to the start: no scan, no candidates, no note.
    func reset() {
        work?.cancel()
        work = nil
        generation += 1
        phase = .idle
        candidates = []
        autoLoadedVIN = nil
        verifyNote = nil
    }

    /// The candidate's VIN for the field. Candidates that need checking set `verifyNote`.
    func pick(_ candidate: VINCandidate) -> String {
        switch candidate.tier {
        case .barcodeValid, .textValid: verifyNote = nil
        case .textValidAfterOIQMapping, .textValidAfterOneSwap: verifyNote = Self.checkCharactersNote
        case .checksumMismatchNearVIN: verifyNote = Self.checksumNote
        }
        return candidate.vin
    }

    // MARK: Work

    /// Internal failures with fixed wording.
    private enum ScanFailure: Error {
        case photoNotLoaded
    }

    /// Claims the model for a new scan: ignored while busy; otherwise sets `phase` synchronously and starts a
    /// new generation.
    private func begin(_ busy: Phase) -> Bool {
        guard !isBusy else { return false }
        generation += 1
        phase = busy
        candidates = []
        autoLoadedVIN = nil
        photoVINTaken = false
        // `verifyNote` stays: it belongs to the VIN already in the field and lasts until that text changes or a
        // look-up starts (the sheet clears it then), not until the next scan.
        return true
    }

    /// Runs `body` in a task owned by the model and waits for it. Its outcome is published only while the
    /// generation it started in is still current.
    private func perform(
        failureText: @escaping @Sendable (any Error) -> String,
        _ body: @escaping @Sendable () async throws -> [VINCandidate]
    ) async {
        let mine = generation
        let task = Task { @MainActor [weak self] in
            let outcome: Result<[VINCandidate], any Error>
            do {
                outcome = .success(try await body())
            } catch {
                outcome = .failure(error)
            }
            self?.finish(outcome, generation: mine, failureText: failureText)
        }
        work = task
        await task.value
        if work == task { work = nil }
    }

    private func finish(
        _ outcome: Result<[VINCandidate], any Error>, generation mine: Int,
        failureText: (any Error) -> String
    ) {
        guard mine == generation else { return }
        switch outcome {
        case .success(let found):
            candidates = found
            phase = found.isEmpty ? .noResult : .results
        case .failure(let error) where error is CancellationError:
            phase = .idle
        case .failure(let error):
            candidates = []
            phase = .failed(failureText(error))
        }
    }

    /// A progress report counts only for the current search, and only while it is still searching (a report
    /// queued behind the result never puts the sheet back to "searching"). Progress never steps backwards.
    private func report(done: Int, total: Int, generation mine: Int) {
        guard mine == generation, case .searchingVideo(let current, _) = phase, done >= current else { return }
        phase = .searchingVideo(done: done, total: total)
    }

    /// Fixed sentences only: a system error's own text can hold a file path, and a reader error could hold
    /// recognized text.
    private nonisolated static func photoFailureText(_ error: any Error) -> String {
        switch error {
        case VINScanError.unreadableImage: unreadablePhotoText
        case ScanFailure.photoNotLoaded: photoNotLoadedText
        default: readFailedText
        }
    }

    private nonisolated static func videoFailureText(_ error: any Error) -> String {
        switch error {
        case MediaError.noVideoTrack: noPictureText
        default: videoFailedText
        }
    }
}

extension VINCandidate {
    /// A read the report may load by itself: it passes its check digit as read, or only an O, I or Q had to
    /// become a digit (those letters never occur in a VIN) and the model-year character is one a real VIN can
    /// have (never I, O, Q, U, Z or 0). Swapped letters and check-digit guesses always wait for the mechanic.
    /// How many frames showed the read is not used: the phone's text recognition finds fewer frames than the
    /// simulator's on the same clip.
    var isLoadable: Bool {
        tier <= .textValid || (tier == .textValidAfterOIQMapping && hasPlausibleYearCharacter)
    }

    /// Position 10 of a VIN is the model year: 1-9 or a letter other than I, O, Q, U, Z.
    var hasPlausibleYearCharacter: Bool {
        let characters = Array(vin)
        guard characters.count == 17 else { return false }
        return !"IOQUZ0".contains(characters[9])
    }
}

extension VINCandidate.Source {
    var isVideo: Bool {
        if case .video = self { true } else { false }
    }
}
