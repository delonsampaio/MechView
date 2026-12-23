import SwiftUI

/// The full-screen camera: record, pause, resume, done. Controls sit in the thumb zone.
struct BayCameraView: View {
    @State var model: BayCameraViewModel
    let onClose: () -> Void
    /// The recording became a run; show it being processed.
    let onStarted: (UUID) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var asksToDiscard = false
    @State private var asksToDelete = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let camera = model.recorder as? CaptureBayRecorder, showsPicture {
                CameraPreview(recorder: camera).ignoresSafeArea()
            }
            // Keeps the clock and the timer readable over a bright bay.
            LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
                .allowsHitTesting(false)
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
        .confirmationDialog("Delete this recording?", isPresented: $asksToDelete, titleVisibility: .visible) {
            Button("Delete recording", role: .destructive) { Task { await model.deleteRecovered() } }
            Button("Keep it", role: .cancel) {}
        }
        .onDisappear { Task { await model.close() } }
    }

    private var showsPicture: Bool {
        [.ready, .recording, .paused].contains(model.state)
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
                Text(timerText)
                    .font(.title2.weight(.bold).monospacedDigit())
                    .foregroundStyle(timerInk)
                    .accessibilityIdentifier("camera.timer")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(timerFill, in: Capsule())
            }
            HStack {
                if model.canClose {
                    Button {
                        if model.state == .paused, model.hasFootage { asksToDiscard = true } else { onClose() }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.title2.weight(.semibold))
                            .frame(width: 56, height: 56)
                            .modifier(Backing(shape: Circle()))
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

    /// Red while recording, amber while paused: readable at arm's length.
    private var timerFill: Color {
        switch model.state {
        case .recording: .red
        case .paused: .orange
        default: .black.opacity(0.65)
        }
    }

    private var timerInk: Color {
        if model.state == .paused { return .black }
        return model.isLong && model.state != .recording ? .orange : .white
    }

    /// Thick segments that move only in colour while recording, gray otherwise.
    private var meter: some View {
        let count = 16
        let lit = Int((model.level * Double(count)).rounded())
        return HStack(spacing: 8) {
            Image(systemName: "mic.fill")
            HStack(spacing: 3) {
                ForEach(0..<count, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(index < lit ? segmentColor(index, of: count) : Color.white.opacity(0.2))
                        .frame(height: 16)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone level")
        .accessibilityValue("\(Int(model.level * 100)) percent")
        .accessibilityIdentifier("camera.meter")
    }

    private func segmentColor(_ index: Int, of count: Int) -> Color {
        guard model.state == .recording else { return .gray }
        return index < count * 3 / 4 ? .green : .orange
    }

    private var controls: some View {
        VStack(spacing: 14) {
            messageText
            meter
            // Done has its own row, so a double tap on Pause lands on Resume, not on it.
            if model.state == .paused {
                bigButton("Done", "checkmark", .blue, id: "camera.done") { await model.done() }
            }
            HStack(spacing: 12) {
                if model.torchAvailable {
                    Button {
                        Task { await model.toggleTorch() }
                    } label: {
                        Image(systemName: model.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                            .font(.title2)
                            .foregroundStyle(model.torchOn ? Color.black : Color.white)
                            .frame(width: 64, height: 64)
                            .background(model.torchOn ? Color.yellow : Color(white: 0.22), in: Circle())
                    }
                    .accessibilityLabel(model.torchOn ? "Turn flashlight off" : "Turn flashlight on")
                    .accessibilityIdentifier("camera.torch")
                }
                switch model.state {
                case .recording:
                    bigButton("Pause", "pause.fill", Color(white: 0.22), id: "camera.pause") { await model.pause() }
                case .paused:
                    bigButton("Resume", "record.circle", .red, id: "camera.resume") { await model.resume() }
                default:
                    bigButton("Record", "record.circle", .red, id: "camera.record") { await model.record() }
                }
            }
        }
        .padding(14)
        .modifier(Backing(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)))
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
            if let info = recordingInfo {
                Text(info)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("camera.recordingInfo")
            }
            messageText
            bigButton("Analyze it", "checkmark", .blue, id: "camera.analyze") { await model.analyzeRecovered() }
            Button {
                asksToDelete = true
            } label: {
                Label("Delete it", systemImage: "trash")
                    .foregroundStyle(.red)
                    .frame(minWidth: 120, minHeight: 56)
                    .contentShape(Rectangle())
            }
            .padding(.top, 12)
            .accessibilityIdentifier("camera.delete")
        }
    }

    /// "1:42 · Today at 5:40 PM": how long it is and when it was filmed.
    private var recordingInfo: String? {
        let length = model.recordedSeconds.map { String(format: "%d:%02d", Int($0) / 60, Int($0) % 60) }
        let when = model.recordedAt.map { date -> String in
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            formatter.doesRelativeDateFormatting = true
            return formatter.string(from: date)
        }
        let parts = [length, when].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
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

/// A dark blur with a faint edge, so controls stay readable over a bright picture.
private struct Backing<S: Shape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        content
            .background(.black.opacity(0.35), in: shape)
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.stroke(.white.opacity(0.2), lineWidth: 1))
    }
}
