import SwiftUI
import AVFoundation

struct CameraPreviewView: UIViewRepresentable {
    @EnvironmentObject var viewModel: CameraViewModel
    
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        let previewLayer = AVCaptureVideoPreviewLayer(session: viewModel.session)
        previewLayer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(previewLayer)
        context.coordinator.previewLayer = previewLayer
        
        let tapGesture = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(tapGesture)
        
        return view
    }
    
    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.previewLayer?.frame = uiView.bounds
        if let device = viewModel.session.inputs.first as? AVCaptureDeviceInput {
            viewModel.applyManualSettings(to: device.device)
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }
    
    class Coordinator: NSObject {
        var parent: CameraPreviewView
        var previewLayer: AVCaptureVideoPreviewLayer?
        
        init(_ parent: CameraPreviewView) {
            self.parent = parent
        }
        
        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let device = parent.viewModel.session.inputs.first as? AVCaptureDeviceInput,
                  let previewLayer = previewLayer else { return }
            
            let point = gesture.location(in: gesture.view)
            let layerPoint = previewLayer.convert(point, from: gesture.view!.layer)
            
            do {
                try device.device.lockForConfiguration()
                if device.device.isFocusPointOfInterestSupported {
                    device.device.focusPointOfInterest = layerPoint
                    device.device.focusMode = .autoFocus
                }
                if device.device.isExposurePointOfInterestSupported {
                    device.device.exposurePointOfInterest = layerPoint
                    device.device.exposureMode = .autoExpose
                }
                device.device.unlockForConfiguration()
                
                // Trigger haptic
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } catch {
                print("Focus error: \(error)")
            }
        }
    }
}
