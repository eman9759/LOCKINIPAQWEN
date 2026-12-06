import SwiftUI
import AVFoundation

struct CameraPreviewView: UIViewRepresentable {
    @EnvironmentObject var viewModel: CameraViewModel

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        let layer = AVCaptureVideoPreviewLayer(session: viewModel.session)
        layer.videoGravity = .resizeAspectFill
        if let c = layer.connection, c.isVideoOrientationSupported { c.videoOrientation = .portrait }
        view.layer.addSublayer(layer)
        context.coordinator.previewLayer = layer
        view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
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

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let view = g.view, let layer = previewLayer,
                  let input = viewModel.session.inputs.first as? AVCaptureDeviceInput else { return }
            let point = layer.captureDevicePointConverted(fromLayerPoint: g.location(in: view))
            let device = input.device
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = point
                    device.focusMode = .autoFocus
                }
                // Never fight the user's manual exposure with an auto-expose tap.
                if !viewModel.manualExposure, device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = point
                    device.exposureMode = .continuousAutoExposure
                }
                device.unlockForConfiguration()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } catch { print("Focus: \(error)") }
        }
    }
}
