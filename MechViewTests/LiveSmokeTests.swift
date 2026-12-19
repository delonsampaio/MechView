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
///
/// Optional `MECHVIEW_LIVE_KEEP_DIR` (xcodebuild: `TEST_RUNNER_MECHVIEW_LIVE_KEEP_DIR=/some/dir`): the
/// finished run folder is copied into that directory (same folder name) before the temp folder is
/// deleted, and the test also prints each finding's report fields and each Pass 2 box. Any printed
/// string containing the API key has it replaced with `***`.
enum LiveSmoke {
    static let clipVariable = "MECHVIEW_LIVE_CLIP"
    static let keepDirVariable = "MECHVIEW_LIVE_KEEP_DIR"

    static var keepDir: URL? {
        let value = ProcessInfo.processInfo.environment[keepDirVariable]
        return (value?.isEmpty == false) ? URL(fileURLWithPath: value!, isDirectory: true) : nil
    }

    /// Masks the key in anything about to be printed.
    static func scrub(_ text: String, key: String) -> String {
        key.isEmpty ? text : text.replacingOccurrences(of: key, with: Redactor.mask)
    }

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
            print(LiveSmoke.scrub("LIVE failed at \(state.failedStage?.rawValue ?? "?"): \(state.failureMessage ?? "")", key: key))
        }
        #expect(state.stage == .rendered)

        let report = try await pipeline.report(for: run)
        let arrows = report.findings.filter(\.hasArrow).count
        print("LIVE findings: \(report.findings.count), with arrow: \(arrows)")
        print("LIVE total: \(String(format: "%.1f", Date().timeIntervalSince(started))) s")

        if let keepDir = LiveSmoke.keepDir {
            // Runs after `state` is read, so `state.revision` is the finished revision.
            let runFolder = store.url(for: .compressed, run: run).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: keepDir, withIntermediateDirectories: true)
            let kept = keepDir.appendingPathComponent(runFolder.lastPathComponent, isDirectory: true)
            try? FileManager.default.removeItem(at: kept)
            try FileManager.default.copyItem(at: runFolder, to: kept)
            print("LIVE kept run folder: \(kept.lastPathComponent)")

            func line(_ text: String) { print(LiveSmoke.scrub(text, key: key)) }
            for entry in report.findings {
                let f = entry.finding
                line("LIVE finding \(f.id): component=\(f.component) severity=\(f.severity.rawValue) "
                    + "category=\(f.category.rawValue) t=\(f.timestampSeconds) "
                    + "measured=\(f.measuredValue ?? "-") hasArrow=\(entry.hasArrow)")
                line("LIVE   summary: \(f.customerSummary)")
                let file = store.url(for: .pass2(state.revision, f.id), run: run)
                if let data = try? Data(contentsOf: file),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let used = (json["usedTimestamp"] as? Double).map { String($0) } ?? "?"
                    let box = (json["box_2d"] as? [Int]).map { "\($0)" } ?? "none"
                    line("LIVE   pass2 \(f.id): usedTimestamp=\(used) box_2d=\(box)")
                } else {
                    line("LIVE   pass2 \(f.id): no result file")
                }
            }
        }
    }
}
