import Foundation
import MechViewKit
import Testing
@testable import MechView

/// Pass-through annotator: the live smoke test checks the network stages, not drawing.
private struct PassThroughAnnotator: Annotating {
    func annotate(frameJPEG: Data, box: NormalizedBox?, severity: Severity) async throws -> Data { frameJPEG }
}

/// One real run against the Gemini API. Skipped (not failed) unless both are present:
/// - `MECHVIEW_LIVE_CLIP`: path of a short video file. Pass it to xcodebuild as
///   `TEST_RUNNER_MECHVIEW_LIVE_CLIP=/path/clip.mov` so it reaches the test process.
/// - a real `GEMINI_API_KEY` in the built app's Info.plist (from the gitignored `Secrets.xcconfig`).
/// Prints only stage names, counts and timings: never the key, URLs or request headers.
enum LiveSmoke {
    static let clipVariable = "MECHVIEW_LIVE_CLIP"

    static var clipPath: String? {
        let value = ProcessInfo.processInfo.environment[clipVariable]
        return (value?.isEmpty == false) ? value : nil
    }

    static var apiKey: String? {
        try? SecretsLoader.apiKey(from: Bundle.main.infoDictionary ?? [:])
    }

    static var isConfigured: Bool { clipPath != nil && apiKey != nil }
}

@Suite(.serialized)
struct LiveSmokeTests {
    @Test(
        .enabled(
            if: LiveSmoke.isConfigured,
            "Set MECHVIEW_LIVE_CLIP (xcodebuild: TEST_RUNNER_MECHVIEW_LIVE_CLIP) to a short video and put a real GEMINI_API_KEY in Secrets.xcconfig."),
        .timeLimit(.minutes(15))
    )
    func realPipelineRunsEndToEnd() async throws {
        let clip = URL(fileURLWithPath: try #require(LiveSmoke.clipPath))
        let key = try #require(LiveSmoke.apiKey)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MechViewLive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileInspectionStore(root: root)

        let duration = try await VideoFile.loadDuration(of: clip)
        let run = try await store.createRun(copying: clip, durationSeconds: duration).id

        let client = GeminiRESTClient(authorizer: APIKeyAuthorizer(apiKey: key), transport: URLSessionTransport())
        let service = GeminiVideoService(client: client, store: store, now: { Date() })
        let pipeline = ReportPipeline(
            store: store, service: service, compressor: VideoCompressor(),
            frameFactory: FrameExtractorFactory(), annotator: PassThroughAnnotator())

        let started = Date()
        let stream = await pipeline.updates()
        let watcher = Task { () -> [(RunStage, Double)] in
            var seen: [(RunStage, Double)] = []
            for await state in stream {
                if seen.last?.0 != state.stage { seen.append((state.stage, Date().timeIntervalSince(started))) }
                if state.stage == .rendered || state.stage == .failed { break }
            }
            return seen
        }

        await pipeline.start(run: run, config: GeminiRunConfig())
        let stages = await watcher.value

        print("LIVE clip duration: \(String(format: "%.1f", duration)) s")
        for (stage, seconds) in stages { print("LIVE stage \(stage.rawValue) at \(String(format: "%.1f", seconds)) s") }

        let state = try await store.state(for: run)
        if state.stage == .failed {
            print("LIVE failed at \(state.failedStage?.rawValue ?? "?"): \(state.failureMessage ?? "")")
        }
        #expect(state.stage == .rendered)

        let report = try await pipeline.report(for: run)
        let arrows = report.findings.filter(\.hasArrow).count
        print("LIVE findings: \(report.findings.count), with arrow: \(arrows)")
        print("LIVE total: \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
    }
}
