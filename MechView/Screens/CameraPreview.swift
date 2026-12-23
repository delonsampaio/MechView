@preconcurrency import AVFoundation
import SwiftUI

/// The live picture. It follows the phone's orientation and tells the recorder how a recording should be turned.
struct CameraPreview: UIViewRepresentable {
    let recorder: CaptureBayRecorder

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = recorder.session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        view.follow(recorder)
    }

    final class PreviewView: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        private var coordinator: AVCaptureDevice.RotationCoordinator?
        private var observation: NSKeyValueObservation?

        func follow(_ recorder: CaptureBayRecorder) {
            guard coordinator == nil, let camera = CaptureBayRecorder.preferredCamera() else { return }
            let coordinator = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: previewLayer)
            self.coordinator = coordinator
            observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) {
                [weak self] _, _ in
                Task { @MainActor in self?.turnPreview() }
            }
            Task {
                await recorder.setAngleSource { [weak coordinator] in
                    coordinator?.videoRotationAngleForHorizonLevelCapture
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            turnPreview()
        }

        private func turnPreview() {
            guard let angle = coordinator?.videoRotationAngleForHorizonLevelPreview,
                  let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(angle) else { return }
            connection.videoRotationAngle = angle
        }
    }
}
