import SwiftUI
import AVFoundation

struct CameraPreviewView: UIViewRepresentable {
    @EnvironmentObject var viewModel: CameraViewModel

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        let previewLayer = AVCaptureVideoPreviewLayer(session: viewModel.session)
        previewLayer.videoGravity = .resizeAspectFill
        if let connection = previewLayer.connection, connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
        view.layer.addSublayer(previewLayer)
        context.coordinator.previewLayer = previewLayer

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.previewLayer?.frame = uiView.bounds
    }

    func makeCoordinator() -> Coordinator { Coordinator(viewModel: viewModel) }

    class Coordinator: NSObject {
        let viewModel: CameraViewModel
        weak var previewLayer: AVCaptureVideoPreviewLayer?

        init(viewModel: CameraViewModel) { self.viewModel = viewModel }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view,
                  let layer = previewLayer,
                  let input = viewModel.session.inputs.first as? AVCaptureDeviceInput else { return }

            // Convert view point -> normalized device point (0...1), as AVFoundation requires.
            let devicePoint = layer.captureDevicePointConverted(fromLayerPoint: gesture.location(in: view))
            let device = input.device
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    device.exposureMode = .autoExpose
                }
                device.unlockForConfiguration()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } catch { print("Focus error: \(error)") }
        }
    }
}
