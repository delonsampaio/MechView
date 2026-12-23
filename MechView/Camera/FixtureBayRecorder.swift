#if DEBUG
import Foundation

/// A pretend camera for UI tests and unit tests: a stretch is a few bytes in a file.
actor FixtureBayRecorder: BayRecorder {
    private let readiness: RecorderReadiness
    private(set) var prepared = 0
    private(set) var started = 0
    private(set) var shutDown = false
    private var torch = false
    /// Makes starting take a while, like a real camera.
    private let startDelay: Duration?
    nonisolated let interruptions = AsyncStream<Void> { _ in }

    init(readiness: RecorderReadiness = .ready, startDelay: Duration? = nil) {
        self.startDelay = startDelay
        self.readiness = readiness
    }

    func prepare() -> RecorderReadiness {
        prepared += 1
        return readiness
    }

    func startSegment(to url: URL) async throws {
        if let startDelay { try await Task.sleep(for: startDelay) }
        started += 1
        try Data(repeating: 1, count: 16).write(to: url)
    }

    func finishSegment() -> Bool { true }
    func setTorch(_ on: Bool) { torch = on }
    func reading() -> RecorderReading { RecorderReading(decibels: -20, torchOn: torch, torchAvailable: true) }
    func shutdown() { shutDown = true }
}
#endif
