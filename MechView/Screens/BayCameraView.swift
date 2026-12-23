import SwiftUI

/// The full-screen camera: record, pause, resume, done. Controls sit in the thumb zone.
struct BayCameraView: View {
    @State var model: BayCameraViewModel
    let onClose: () -> Void
    /// The recording became a run; show it being processed.
    let onStarted: (UUID) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var asksToDiscard = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let camera = model.recorder as? CaptureBayRecorder, showsPicture {
                CameraPreview(recorder: camera).ignoresSafeArea()
            }
            content
        }
        .preferredColorScheme(.dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .sensoryFeedback(.impact, trigger: model.state)
        .task {
            await model.open()
            while !Task.isCancelled {
                await model.tick()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .task {
            for await _ in model.recorder.interruptions { await model.interrupted() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { Task { await model.interrupted() } }
        }
        .onChange(of: model.startedRun) { _, run in
            if let run, !model.lostPart { onStarted(run) }
        }
        .alert("Part of the recording was lost", isPresented: .constant(model.startedRun != nil && model.lostPart)) {
            Button("OK") {
                if let run = model.startedRun { onStarted(run) }
            }
        } message: {
            Text("One stretch couldn't be read. The rest is being analyzed.")
        }
        .confirmationDialog("Discard this recording?", isPresented: $asksToDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) {
                model.discard()
                onClose()
            }
            Button("Keep it", role: .cancel) {}
        }
        .onDisappear { Task { await model.close() } }
    }

    private var showsPicture: Bool {
        [.ready, .recording, .paused].contains(model.state)
    }

    private var canClose: Bool {
        model.state != .recording && model.state != .finishing
    }

    private var content: some View {
        VStack(spacing: 16) {
            topBar
            Spacer(minLength: 0)
            switch model.state {
            case .starting:
                ProgressView()
                Spacer(minLength: 0)
            case .finishing:
                ProgressView("Preparing your recording\u{2026}")
                Spacer(minLength: 0)
            case .recover:
                recoverPanel
                Spacer(minLength: 0)
            case .blocked(let why):
                blockedPanel(why)
                Spacer(minLength: 0)
            case .ready, .recording, .paused:
                controls
            }
        }
        .padding(16)
        // Without this the accent colour tints the labels, and Done vanishes into its blue button.
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private var topBar: some View {
        ZStack {
            if showsPicture {
                HStack(spacing: 8) {
                    if model.state == .recording {
                        Circle().fill(.red).frame(width: 12, height: 12).accessibilityHidden(true)
                    }
                    Text(timerText)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(model.isLong ? Color.orange : Color.white)
                        .accessibilityIdentifier("camera.timer")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.55), in: Capsule())
            }
            HStack {
                if canClose {
                    Button {
                        if model.state == .paused, model.hasFootage { asksToDiscard = true } else { onClose() }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.title2.weight(.semibold))
                            .frame(width: 56, height: 56)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel("Close camera")
                    .accessibilityIdentifier("camera.close")
                }
                Spacer()
            }
        }
        .frame(minHeight: 56)
    }

    private var timerText: String {
        let total = Int(model.elapsed)
        let time = String(format: "%d:%02d", total / 60, total % 60)
        let paused = model.state == .paused ? "Paused  " : ""
        return paused + time + (model.isLong ? "  Long video" : "")
    }

    private var controls: some View {
        VStack(spacing: 14) {
            messageText
            HStack(spacing: 8) {
                Image(systemName: "mic.fill").accessibilityHidden(true)
                ProgressView(value: model.level)
                    .tint(.green)
                    .accessibilityLabel("Microphone level")
                    .accessibilityIdentifier("camera.meter")
            }
            HStack(spacing: 12) {
                if model.torchAvailable {
                    Button {
                        Task { await model.toggleTorch() }
                    } label: {
                        Image(systemName: model.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                            .font(.title2)
                            .frame(width: 64, height: 64)
                            .background(model.torchOn ? Color.yellow.opacity(0.85) : Color.white.opacity(0.2), in: Circle())
                    }
                    .accessibilityLabel(model.torchOn ? "Turn flashlight off" : "Turn flashlight on")
                    .accessibilityIdentifier("camera.torch")
                }
                switch model.state {
                case .recording:
                    bigButton("Pause", "pause.fill", .white.opacity(0.2), id: "camera.pause") { await model.pause() }
                case .paused:
                    bigButton("Resume", "record.circle", .red, id: "camera.resume") { await model.resume() }
                    bigButton("Done", "checkmark", .blue, id: "camera.done") { await model.done() }
                default:
                    bigButton("Record", "record.circle", .red, id: "camera.record") { await model.record() }
                }
            }
        }
        .padding(14)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func bigButton(
        _ title: String, _ image: String, _ color: Color, id: String, action: @escaping () async -> Void
    ) -> some View {
        Button {
            Task { await action() }
        } label: {
            Label(title, systemImage: image)
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(color, in: Capsule())
        }
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private var messageText: some View {
        if let message = model.message {
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("camera.message")
        }
    }

    private var recoverPanel: some View {
        VStack(spacing: 14) {
            Text("Unfinished recording").font(.title3.weight(.semibold))
            messageText
            bigButton("Analyze it", "checkmark", .blue, id: "camera.analyze") { await model.analyzeRecovered() }
            bigButton("Delete it", "trash", .red, id: "camera.delete") { await model.deleteRecovered() }
        }
    }

    private func blockedPanel(_ why: String) -> some View {
        VStack(spacing: 14) {
            Text(why)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("camera.message")
            if let url = URL(string: UIApplication.openSettingsURLString) {
                Link("Open Settings", destination: url).frame(minHeight: 56)
            }
        }
    }
}
