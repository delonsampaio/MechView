import Foundation
import MechViewKit
import Observation
import UIKit

/// The camera screen's state: ready, recording, paused, then joined and handed to the import.
@MainActor @Observable
final class BayCameraViewModel: Identifiable {
    enum State: Equatable {
        case starting
        /// A recording from earlier was never analyzed.
        case recover
        case ready, recording, paused, finishing
        /// The camera can't be used; the text says why.
        case blocked(String)
    }

    static let minimumFreeBytes: Int64 = 500_000_000
    static let longSeconds = 180.0

    private(set) var state = State.starting
    private(set) var message: String?
    /// Set once the recording became a run.
    private(set) var startedRun: UUID?
    private(set) var lostPart = false
    private(set) var level = 0.0
    private(set) var torchOn = false
    private(set) var torchAvailable = false
    /// Recorded time only, pauses left out.
    private(set) var elapsed = 0.0
    var isLong: Bool { elapsed >= Self.longSeconds }
    /// About a leftover recording, so the mechanic knows which car it was.
    private(set) var recordedAt: Date?
    private(set) var recordedSeconds: Double?

    let recorder: any BayRecorder
    private let store: PendingRecordingStore
    @ObservationIgnored private let importRecording: @MainActor (URL) async -> ImportOutcome
    @ObservationIgnored private let duration: @Sendable (URL) async throws -> Double
    @ObservationIgnored private let join: @Sendable ([URL], URL) async throws -> (url: URL, skipped: Int)
    @ObservationIgnored private let freeBytes: () -> Int64
    @ObservationIgnored private let idleTimer: any IdleTimerControlling
    @ObservationIgnored private let now: () -> Date

    /// Time recorded in the finished stretches.
    @ObservationIgnored private var banked = 0.0
    @ObservationIgnored private var stretchBegan: Date?
    /// An action is in flight, so a second tap does nothing.
    private var busy = false
    @ObservationIgnored private var interruptedWhileBusy = false

    init(
        recorder: any BayRecorder,
        store: PendingRecordingStore,
        importRecording: @escaping @MainActor (URL) async -> ImportOutcome,
        duration: @escaping @Sendable (URL) async throws -> Double = { try await VideoFile.loadDuration(of: $0) },
        join: @escaping @Sendable ([URL], URL) async throws -> (url: URL, skipped: Int) = {
            try await SegmentJoiner.join($0, to: $1)
        },
        freeBytes: @escaping () -> Int64 = { HomeViewModel.availableDiskBytes() },
        idleTimer: any IdleTimerControlling,
        now: @escaping () -> Date = { Date() }
    ) {
        self.recorder = recorder
        self.store = store
        self.importRecording = importRecording
        self.duration = duration
        self.join = join
        self.freeBytes = freeBytes
        self.idleTimer = idleTimer
        self.now = now
    }

    var hasFootage: Bool { store.hasRecording }

    /// Not while a stretch is starting, running or being joined: leaving then could orphan the camera.
    var canClose: Bool { !busy && state != .recording && state != .finishing }

    // MARK: Opening and closing

    func open() async {
        idleTimer.setDisabled(true)
        if store.hasRecording {
            state = .recover
            await describeLeftover()
        } else {
            await startCamera()
        }
    }

    private func describeLeftover() async {
        recordedAt = store.startedAt
        var total = 0.0
        for segment in store.segments { total += (try? await duration(segment)) ?? 0 }
        recordedSeconds = total > 0 ? total : nil
    }

    /// Leaving the screen. Whatever was filmed stays on disk.
    func close() async {
        // Once a run exists, Processing holds the screen awake itself; don't undo that.
        if startedRun == nil { idleTimer.setDisabled(false) }
        if state == .recording { _ = await recorder.finishSegment() }
        await recorder.shutdown()
    }

    private func startCamera() async {
        state = .starting
        switch await recorder.prepare() {
        case .ready: state = .ready
        case .cameraDenied:
            state = .blocked("Camera access is off for MechView. Turn it on in Settings to record.")
        case .microphoneDenied:
            state = .blocked("Microphone access is off for MechView. Your narration is what the report is made from, "
                + "so turn it on in Settings to record.")
        case .unavailable:
            state = .blocked("The camera isn't available right now.")
        }
    }

    // MARK: Recording

    func record() async {
        guard state == .ready else { return }
        await startStretch()
    }

    func resume() async {
        guard state == .paused else { return }
        await startStretch()
    }

    private func startStretch() async {
        guard !busy else { return }
        busy = true
        interruptedWhileBusy = false
        message = nil
        if freeBytes() < Self.minimumFreeBytes {
            message = "Not enough free space to record. Free up storage first."
        } else {
            do {
                let url = try store.newSegmentURL(now: now())
                try await recorder.startSegment(to: url)
                stretchBegan = now()
                state = .recording
            } catch {
                message = "Recording couldn't start. Try again."
            }
        }
        busy = false
        if interruptedWhileBusy { await interrupted() }
    }

    func pause() async {
        guard state == .recording, !busy else { return }
        busy = true
        if let began = stretchBegan { banked += now().timeIntervalSince(began) }
        stretchBegan = nil
        elapsed = banked
        // A locked phone still gets to close the file.
        let time = BackgroundTime()
        defer { time.end() }
        let usable = await recorder.finishSegment()
        if !usable { message = "That last part couldn't be saved." }
        state = .paused
        busy = false
    }

    /// A call, a locked screen or the app going to the background.
    func interrupted() async {
        if busy {
            interruptedWhileBusy = true
            return
        }
        guard state == .recording else { return }
        await pause()
        if freeBytes() < Self.minimumFreeBytes {
            message = "Recording stopped: the phone is almost out of space. What you filmed is saved."
        } else {
            message = message ?? "Recording paused. What you filmed is saved."
        }
    }

    func toggleTorch() async {
        await recorder.setTorch(!torchOn)
        await tick()
    }

    /// Refreshes the timer, meter and flashlight.
    func tick() async {
        if let began = stretchBegan { elapsed = banked + now().timeIntervalSince(began) }
        let reading = await recorder.reading()
        level = MicLevel.fraction(decibels: reading.decibels)
        torchOn = reading.torchOn
        torchAvailable = reading.torchAvailable
    }

    // MARK: Finishing

    func done() async {
        guard state == .paused, !busy else { return }
        await finish()
    }

    func analyzeRecovered() async {
        guard state == .recover, !busy else { return }
        await finish()
    }

    /// Throws the recording away and gets ready for a new one.
    func deleteRecovered() async {
        guard state == .recover, !busy else { return }
        discard()
        await startCamera()
    }

    /// Throws the recording away.
    func discard() {
        store.discard()
        banked = 0
        elapsed = 0
        message = nil
    }

    private func finish() async {
        busy = true
        defer { busy = false }
        let wasRecovering = state == .recover
        state = .finishing
        message = nil
        await recorder.setTorch(false)
        let time = BackgroundTime()
        defer { time.end() }
        do {
            let joined = try await join(store.segments, store.joinedURL)
            if try await duration(joined.url) < 1 {
                // With an unreadable stretch this may be all that is left of a long one: keep it.
                if joined.skipped > 0 {
                    state = .recover
                    message = "Part of the recording couldn't be read, and what is left is under a second."
                    return
                }
                discard()
                await startCamera()
                message = "That recording is too short. Record at least a few seconds."
                return
            }
            switch await importRecording(joined.url) {
            case .started(let id):
                lostPart = joined.skipped > 0
                store.discard()
                idleTimer.setDisabled(false)
                startedRun = id
            case .rejected(let text), .failed(let text):
                state = .recover
                message = text
            case .needsConfirmation:
                state = .recover
            }
        } catch {
            state = .recover
            message = wasRecovering
                ? "The recording couldn't be read. You can delete it."
                : "The recording couldn't be prepared. It is kept; try again."
        }
    }
}

/// Asks the system not to suspend the app in the middle of closing or joining a recording.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "bay-camera") { [weak self] in self?.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
