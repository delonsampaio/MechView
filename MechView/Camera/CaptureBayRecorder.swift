@preconcurrency import AVFoundation
import Synchronization

/// The real camera. Everything that touches the session runs on one serial queue, which is the actor's executor.
actor CaptureBayRecorder: BayRecorder {
    private let queue = DispatchSerialQueue(label: "com.delonsampaio.MechView.camera")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Also bound to the preview layer on the main actor, which is what AVFoundation intends.
    nonisolated let session = AVCaptureSession()
    nonisolated let interruptions: AsyncStream<Void>
    private nonisolated let interruption: AsyncStream<Void>.Continuation

    private let output = AVCaptureMovieFileOutput()
    private var device: AVCaptureDevice?
    private var segment: SegmentDelegate?
    private var observers: [any NSObjectProtocol] = []
    /// How the phone was held at the first stretch, kept so all stretches join.
    private var lockedAngle: CGFloat?
    /// Set by `shutdown`, so a start still in flight does not leave the camera on.
    private var closed = false
    private var angleSource: (@MainActor @Sendable () -> CGFloat?)?

    init() {
        (interruptions, interruption) = AsyncStream<Void>.makeStream()
    }

    /// The back camera that can switch lenses for close-ups, where the phone has one.
    nonisolated static func preferredCamera() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera],
            mediaType: .video, position: .back
        ).devices.first
    }

    func setAngleSource(_ source: @escaping @MainActor @Sendable () -> CGFloat?) {
        angleSource = source
    }

    func prepare() async -> RecorderReadiness {
        guard await AVCaptureDevice.requestAccess(for: .video) else { return .cameraDenied }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { return .microphoneDenied }
        if device == nil, !configure() { return .unavailable }
        lockedAngle = nil
        closed = false
        if !session.isRunning { session.startRunning() }
        // Otherwise the phone mutes all haptics while the microphone is in use.
        try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
        return .ready
    }

    private func configure() -> Bool {
        guard let camera = Self.preferredCamera(), let microphone = AVCaptureDevice.default(for: .audio),
              let video = try? AVCaptureDeviceInput(device: camera),
              let audio = try? AVCaptureDeviceInput(device: microphone)
        else { return false }

        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
        guard session.canAddInput(video), session.canAddInput(audio), session.canAddOutput(output) else {
            session.commitConfiguration()
            return false
        }
        session.addInput(video)
        session.addInput(audio)
        session.addOutput(output)
        // A killed app loses at most the last second.
        output.movieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        if let connection = output.connection(with: .video), output.availableVideoCodecTypes.contains(.hevc) {
            output.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.hevc], for: connection)
        }
        session.commitConfiguration()

        if (try? camera.lockForConfiguration()) != nil {
            let frame = CMTime(value: 1, timescale: 30)
            if camera.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }) {
                camera.activeVideoMinFrameDuration = frame
                camera.activeVideoMaxFrameDuration = frame
            }
            // On a lens-switching camera, zoom 1.0 is the ultra-wide; "1x" is the first switch-over.
            if camera.deviceType == .builtInTripleCamera || camera.deviceType == .builtInDualWideCamera,
               let oneX = camera.virtualDeviceSwitchOverVideoZoomFactors.first {
                camera.videoZoomFactor = CGFloat(truncating: oneX)
            }
            camera.unlockForConfiguration()
        }
        device = camera

        for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification] {
            let continuation = interruption
            observers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) { _ in
                continuation.yield()
            })
        }
        return true
    }

    enum Failure: Error { case notReady, didNotStart }

    func startSegment(to url: URL) async throws {
        var angle = lockedAngle
        if angle == nil { angle = await angleSource?() }
        guard !closed else { throw Failure.notReady }
        if !session.isRunning { session.startRunning() }
        // Starting on an inactive connection raises an exception, not an error. No sound means no report.
        guard !output.isRecording, let connection = output.connection(with: .video), connection.isActive,
              output.connection(with: .audio)?.isActive == true
        else { throw Failure.notReady }
        if let angle, connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
        // A file the system ends by itself (full disk, say) has to reach the screen.
        let stopped = interruption
        let delegate = SegmentDelegate { stopped.yield() }
        segment = delegate
        output.startRecording(to: url, recordingDelegate: delegate)
        guard await delegate.started.value(), !closed else {
            if segment === delegate { _ = await finishSegment() }
            throw Failure.didNotStart
        }
        // Kept only once a stretch really started, so a failed try can be redone with the phone turned.
        lockedAngle = angle
    }

    func finishSegment() async -> Bool {
        guard let delegate = segment else { return false }
        delegate.askToStop()
        // Stopping before the file has started would be ignored, and the wait below would never end.
        _ = await delegate.started.value()
        if output.isRecording { output.stopRecording() }
        let usable = await delegate.finished.value()
        if segment === delegate { segment = nil }
        return usable
    }

    func setTorch(_ on: Bool) {
        // The phone turns the flashlight off when hot; asking for it then would raise an exception.
        guard let device, device.hasTorch, device.isTorchAvailable,
              (try? device.lockForConfiguration()) != nil else { return }
        device.torchMode = on ? .on : .off
        device.unlockForConfiguration()
    }

    func reading() -> RecorderReading {
        let power = output.connection(with: .audio)?.audioChannels.first?.averagePowerLevel
        return RecorderReading(
            decibels: power.map(Double.init) ?? -160,
            torchOn: device?.isTorchActive ?? false,
            torchAvailable: device.map { $0.hasTorch && $0.isTorchAvailable } ?? false)
    }

    func shutdown() async {
        closed = true
        if segment != nil { _ = await finishSegment() }
        setTorch(false)
        if session.isRunning { session.stopRunning() }
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        interruption.finish()
    }
}

/// An answer that arrives once, on whatever thread, and can be awaited before or after.
private final class Answer: Sendable {
    private struct Box {
        var value: Bool?
        var waiting: [CheckedContinuation<Bool, Never>] = []
    }

    private let box = Mutex(Box())

    /// The first answer counts.
    func give(_ value: Bool) {
        let waiting = box.withLock { box -> [CheckedContinuation<Bool, Never>] in
            guard box.value == nil else { return [] }
            box.value = value
            defer { box.waiting = [] }
            return box.waiting
        }
        waiting.forEach { $0.resume(returning: value) }
    }

    func value() async -> Bool {
        await withCheckedContinuation { continuation in
            let ready = box.withLock { box -> Bool? in
                if box.value == nil { box.waiting.append(continuation) }
                return box.value
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}

private final class SegmentDelegate: NSObject, AVCaptureFileOutputRecordingDelegate, Sendable {
    let started = Answer()
    let finished = Answer()
    private let asked = Mutex(false)
    private let onStoppedByItself: @Sendable () -> Void

    init(onStoppedByItself: @escaping @Sendable () -> Void) {
        self.onStoppedByItself = onStoppedByItself
    }

    /// We are stopping it, so the end that follows is not news.
    func askToStop() {
        asked.withLock { $0 = true }
    }

    func fileOutput(
        _ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]
    ) {
        started.give(true)
    }

    func fileOutput(
        _ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection], error: (any Error)?
    ) {
        // An interrupted recording reports an error even when the file is fine.
        let usable = error.map {
            (($0 as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) ?? false
        } ?? true
        started.give(false)
        finished.give(usable)
        if !asked.withLock({ $0 }) { onStoppedByItself() }
    }
}
