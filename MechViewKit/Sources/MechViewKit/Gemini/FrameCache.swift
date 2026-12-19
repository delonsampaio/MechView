import Foundation

/// Shares frame extractions inside one Pass 2 run. Requests are keyed by `round(t * 10)`
/// (0.1 s buckets), so two findings within the same 0.1 s extract once, and a request that
/// arrives while the first is still running waits for it instead of extracting again.
/// The bytes come from the first request of a bucket, so a later finding in the same bucket
/// gets a frame up to 0.05 s away from its own timestamp.
actor FrameCache {
    private let frames: FrameProviding
    private var requests: [Int: Task<Data, Error>] = [:]

    init(frames: FrameProviding) {
        self.frames = frames
    }

    static func bucket(_ seconds: Double) -> Int {
        guard seconds.isFinite else { return 0 }
        return Int(min(max((seconds * 10).rounded(), -1e15), 1e15))
    }

    func jpeg(at seconds: Double) async throws -> Data {
        let key = Self.bucket(seconds)
        let request: Task<Data, Error>
        if let existing = requests[key] {
            request = existing
        } else {
            let frames = frames
            request = Task { try await frames.jpegFrame(atSeconds: seconds) }
            requests[key] = request
        }
        let data: Data
        do {
            data = try await request.value
        } catch {
            // A failed extraction is not cached, so a later fallback may try again.
            requests[key] = nil
            throw error
        }
        try Task.checkCancellation()
        return data
    }
}
