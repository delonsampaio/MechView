import Foundation

/// Why the camera screen can or cannot record.
enum RecorderReadiness: Equatable, Sendable {
    case ready, cameraDenied, microphoneDenied, unavailable
}

/// What the screen polls while the camera runs.
struct RecorderReading: Equatable, Sendable {
    var decibels = -160.0
    var torchOn = false
    var torchAvailable = false
}

/// The camera and microphone. Each stretch between pauses is one movie file.
protocol BayRecorder: Sendable {
    /// Asks for permissions if needed and starts the preview.
    func prepare() async -> RecorderReadiness
    func startSegment(to url: URL) async throws
    /// Returns once the file is closed, `true` if it is usable. Also safe after the system ended it.
    func finishSegment() async -> Bool
    func setTorch(_ on: Bool) async
    func reading() async -> RecorderReading
    func shutdown() async
    /// One element each time the system takes the camera away.
    var interruptions: AsyncStream<Void> { get }
}
