import Foundation
import Testing
@testable import MechView

@MainActor
private final class Rig {
    let store = PendingRecordingStore(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent("cam-\(UUID().uuidString)"))
    let recorder: FixtureBayRecorder
    let idle = Idle()
    var imported: [URL] = []
    var outcome = ImportOutcome.started(UUID())
    var free: Int64 = .max
    var seconds = 10.0
    var skipped = 0
    var time = Date(timeIntervalSince1970: 0)

    final class Idle: IdleTimerControlling {
        var disabled = false
        func setDisabled(_ disabled: Bool) { self.disabled = disabled }
    }

    init(readiness: RecorderReadiness = .ready, startDelay: Duration? = nil) {
        recorder = FixtureBayRecorder(readiness: readiness, startDelay: startDelay)
    }

    lazy var model = BayCameraViewModel(
        recorder: recorder, store: store,
        importRecording: { [unowned self] url in imported.append(url); return outcome },
        duration: { [unowned self] _ in await seconds },
        join: { [unowned self] segments, _ in (segments[0], await skipped) },
        freeBytes: { [unowned self] in free },
        idleTimer: idle, now: { [unowned self] in time })

    func advance(_ by: TimeInterval) async {
        time += by
        await model.tick()
    }
}

@MainActor
struct BayCameraViewModelTests {
    @Test func recordPauseResumeDoneImportsOnceAndDeletesTheRecording() async {
        let rig = Rig()
        await rig.model.open()
        #expect(rig.model.state == .ready)
        #expect(rig.idle.disabled)
        await rig.model.record()
        await rig.advance(5)
        await rig.model.pause()
        await rig.advance(60)
        #expect(rig.model.elapsed == 5, "Paused time is not counted")
        await rig.model.resume()
        await rig.advance(2)
        #expect(rig.model.elapsed == 7)
        await rig.model.pause()
        #expect(rig.store.segments.count == 2)
        await rig.model.done()
        #expect(rig.imported.count == 1)
        #expect(rig.model.startedRun != nil)
        #expect(!rig.store.hasRecording)
    }

    @Test func doubleTapsDoNothingTwice() async {
        let rig = Rig()
        await rig.model.open()
        async let a: Void = rig.model.record()
        async let b: Void = rig.model.record()
        _ = await (a, b)
        #expect(await rig.recorder.started == 1)
        await rig.model.done()
        #expect(rig.imported.isEmpty, "Done only works once paused")
        await rig.model.pause()
        async let c: Void = rig.model.done()
        async let d: Void = rig.model.done()
        _ = await (c, d)
        #expect(rig.imported.count == 1)
    }

    @Test func anInterruptionPausesAndKeepsTheStretch() async {
        let rig = Rig()
        await rig.model.open()
        await rig.model.record()
        await rig.advance(3)
        await rig.model.interrupted()
        #expect(rig.model.state == .paused)
        #expect(rig.store.segments.count == 1)
        #expect(rig.model.message?.contains("saved") == true)
        await rig.model.interrupted()
        #expect(rig.model.state == .paused)
    }

    @Test func aRefusedImportKeepsTheRecording() async {
        let rig = Rig()
        rig.outcome = .rejected("No room.")
        await rig.model.open()
        await rig.model.record()
        await rig.model.pause()
        await rig.model.done()
        #expect(rig.model.state == .recover)
        #expect(rig.model.message == "No room.")
        #expect(rig.store.hasRecording)
        rig.outcome = .started(UUID())
        await rig.model.analyzeRecovered()
        #expect(rig.model.startedRun != nil)
        #expect(!rig.store.hasRecording)
    }

    @Test func aRecordingUnderASecondIsDiscarded() async {
        let rig = Rig()
        rig.seconds = 0.4
        await rig.model.open()
        await rig.model.record()
        await rig.model.pause()
        await rig.model.done()
        #expect(rig.imported.isEmpty)
        #expect(!rig.store.hasRecording)
        #expect(rig.model.state == .ready)
        #expect(rig.model.message?.contains("too short") == true)
    }

    @Test func tooLittleSpaceBlocksRecording() async {
        let rig = Rig()
        rig.free = 100_000_000
        await rig.model.open()
        await rig.model.record()
        #expect(rig.model.state == .ready)
        #expect(await rig.recorder.started == 0)
        #expect(rig.model.message?.contains("space") == true)
    }

    @Test func aRefusedMicrophoneNeverRecords() async {
        let rig = Rig(readiness: .microphoneDenied)
        await rig.model.open()
        guard case .blocked(let why) = rig.model.state else { Issue.record("\(rig.model.state)"); return }
        #expect(why.contains("Microphone"))
        await rig.model.record()
        #expect(await rig.recorder.started == 0)
    }

    @Test func aLeftoverIsOfferedAndCanBeDeletedEvenIfUnreadable() async throws {
        let rig = Rig()
        try Data([1]).write(to: try rig.store.newSegmentURL(now: Date()))
        await rig.model.open()
        #expect(rig.model.state == .recover)
        #expect(await rig.recorder.prepared == 0, "No camera needed to deal with it")
        await rig.model.deleteRecovered()
        #expect(!rig.store.hasRecording)
        #expect(rig.model.state == .ready)
    }

    @Test func closingStopsTheCameraAndLetsTheScreenSleep() async {
        let rig = Rig()
        await rig.model.open()
        await rig.model.record()
        await rig.model.close()
        #expect(!rig.idle.disabled)
        #expect(await rig.recorder.shutDown)
        #expect(rig.store.hasRecording, "Closing keeps what was filmed")
    }

    @Test func pastThreeMinutesIsLong() async {
        let rig = Rig()
        await rig.model.open()
        await rig.model.record()
        await rig.advance(179)
        #expect(!rig.model.isLong)
        await rig.advance(1)
        #expect(rig.model.isLong)
    }

    @Test func theCameraCannotBeClosedWhileARecordingIsStarting() async throws {
        let rig = Rig(startDelay: .milliseconds(300))
        await rig.model.open()
        #expect(rig.model.canClose)
        let start = Task { await rig.model.record() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!rig.model.canClose)
        await start.value
        #expect(!rig.model.canClose, "Nor while recording")
        await rig.model.pause()
        #expect(rig.model.canClose)
    }

    @Test func runningOutOfSpaceMidRecordingSaysSo() async {
        let rig = Rig()
        await rig.model.open()
        await rig.model.record()
        rig.free = 1_000
        await rig.model.interrupted()
        #expect(rig.model.state == .paused)
        #expect(rig.model.message?.contains("space") == true)
    }

    @Test func aShortReadablePartDoesNotThrowTheRestAway() async {
        let rig = Rig()
        rig.seconds = 0.4
        rig.skipped = 1
        await rig.model.open()
        await rig.model.record()
        await rig.model.pause()
        await rig.model.done()
        #expect(rig.model.state == .recover)
        #expect(rig.store.hasRecording)
        #expect(rig.imported.isEmpty)
    }

    @Test func finishingTurnsTheFlashlightOff() async {
        let rig = Rig()
        rig.outcome = .rejected("No room.")
        await rig.model.open()
        await rig.model.toggleTorch()
        #expect(rig.model.torchOn)
        await rig.model.record()
        await rig.model.pause()
        await rig.model.done()
        #expect(await !rig.recorder.reading().torchOn)
    }

    @Test func closingAfterTheRunStartedLeavesTheScreenHoldToProcessing() async {
        let rig = Rig()
        await rig.model.open()
        await rig.model.record()
        await rig.model.pause()
        await rig.model.done()
        #expect(!rig.idle.disabled, "Released before Processing takes its own")
        rig.idle.disabled = true  // Processing's hold
        await rig.model.close()
        #expect(rig.idle.disabled)
    }

    @Test func aLeftoverSaysWhenItWasFilmedAndHowLongItIs() async throws {
        let rig = Rig()
        let filmed = Date(timeIntervalSince1970: 5_000)
        try Data([1]).write(to: try rig.store.newSegmentURL(now: filmed))
        try Data([1]).write(to: try rig.store.newSegmentURL(now: filmed + 60))
        rig.seconds = 40
        await rig.model.open()
        #expect(rig.model.recordedAt == filmed)
        #expect(rig.model.recordedSeconds == 80)
    }
}
