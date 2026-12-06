import Foundation
import AVFoundation
import Vision
import CoreMotion
import SwiftUI
import Photos

class CameraViewModel: NSObject, ObservableObject {
    // MARK: - Published Properties
    @Published var isSessionRunning = false
    @Published var zoomFactor: CGFloat = 1.0
    @Published var aspectRatio: AspectRatioPreset = .threeByFour
    @Published var showManualControls = false
    @Published var shutterSpeed: Double = 1.0
    @Published var iso: Float = 100.0
    @Published var exposureBias: Float = 0.0
    @Published var flashMode: AVCaptureDevice.FlashMode = .off
    @Published var capturedImage: UIImage?
    @Published var showEditor = false
    
    // Tracking & AI
    @Published var trackedFrame: CGRect?
    @Published var trackingStatus: TrackingStatus = .idle
    @Published var pitchAngle: Double = 0.0
    
    // MARK: - AVFoundation
    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let videoQueue = DispatchQueue(label: "com.lockon.visionqueue", qos: .userInteractive)
    private let sequenceHandler = VNSequenceRequestHandler()
    private var currentTrackingRequest: VNTrackObjectRequest?
    
    // MARK: - CoreMotion
    private let motionManager = CMMotionManager()
    
    enum AspectRatioPreset: String, CaseIterable {
        case threeByFour = "3:4"
        case fourByFive = "4:5"
        case oneByOne = "1:1"
        case nineBySixteen = "9:16"
        
        var value: CGFloat {
            switch self {
            case .threeByFour: return 3.0 / 4.0
            case .fourByFive: return 4.0 / 5.0
            case .oneByOne: return 1.0
            case .nineBySixteen: return 9.0 / 16.0
            }
        }
    }
    
    enum TrackingStatus {
        case idle, searching, locked, aligned
    }

    override init() {
        super.init()
        setupSession()
        setupMotion()
    }
    
    private func setupSession() {
        session.beginConfiguration()
        session.sessionPreset = .photo
        
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { return }
        
        do {
            let input = try AVCaptureDeviceInput(device: camera)
            if session.canAddInput(input) { session.addInput(input) }
            if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            
            videoDataOutput.setSampleBufferDelegate(self, queue: videoQueue)
            videoDataOutput.alwaysDiscardsLateVideoFrames = true
            if session.canAddOutput(videoDataOutput) { session.addOutput(videoDataOutput) }
            
            if camera.isExposureModeSupported(.custom) {
                try camera.lockForConfiguration()
                camera.exposureMode = .custom
                camera.unlockForConfiguration()
            }
        } catch {
            print("Camera setup error: \(error)")
        }
        session.commitConfiguration()
    }
    
    private func setupMotion() {
        motionManager.deviceMotionUpdateInterval = 0.1
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] data, error in
            guard let data = data else { return }
            self?.pitchAngle = data.attitude.pitch * (180.0 / .pi)
        }
    }
    
    func startSession() {
        if !session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async {
                self.session.startRunning()
                DispatchQueue.main.async { self.isSessionRunning = true }
            }
        }
    }
    
    func stopSession() {
        if session.isRunning {
            session.stopRunning()
            DispatchQueue.main.async { self.isSessionRunning = false }
        }
    }
    
    func setZoom(_ factor: CGFloat, device: AVCaptureDevice?) {
        guard let device = device else { return }
        do {
            try device.lockForConfiguration()
            let maxZoom = device.activeFormat.videoMaxZoomFactor
            let clampedZoom = max(1.0, min(factor, maxZoom))
            device.videoZoomFactor = clampedZoom
            device.unlockForConfiguration()
            DispatchQueue.main.async { self.zoomFactor = clampedZoom }
        } catch {
            print("Zoom error: \(error)")
        }
    }
    
    func applyManualSettings(to device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            if device.isExposureModeSupported(.custom) {
                device.exposureMode = .custom
                let duration = device.activeFormat.minExposureDuration
                device.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
                device.setExposureTargetBias(exposureBias, completionHandler: nil)
            }
            // REMOVED: device.flashMode = flashMode (Deprecated in iOS 10, handled in photo settings)
            device.unlockForConfiguration()
        } catch {
            print("Manual settings error: \(error)")
        }
    }
    
    func capturePhoto() {
        let settings = AVCapturePhotoSettings()
        settings.flashMode = flashMode
        photoOutput.capturePhoto(with: settings, delegate: self)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
    
    // MARK: - Vision & Tracking
    func runAutoFrame(on image: CVImageBuffer, previewLayer: AVCaptureVideoPreviewLayer, viewSize: CGSize) {
        DispatchQueue.main.async { self.trackingStatus = .searching }
        let request = VNGenerateAttentionBasedSaliencyImageRequest { [weak self] req, err in
            guard let self = self, 
                  let result = req.results?.first as? VNSaliencyImageObservation,
                  let salientObject = result.salientObjects?.first else { 
                DispatchQueue.main.async { self.trackingStatus = .idle }
                return 
            }
            
            // FIXED: Get boundingBox from the first salient object
            let visionRect = salientObject.boundingBox
            
            DispatchQueue.main.async {
                self.trackedFrame = visionRect
                self.trackingStatus = .locked
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                self.startTracking(in: image, initialRect: visionRect)
            }
        }
        
        try? sequenceHandler.perform([request], on: image, orientation: .right)
    }
    
    func startTracking(in image: CVImageBuffer, initialRect: CGRect) {
        // FIXED: Correct class name is VNTrackedRectangleObservation
        let observation = VNTrackedRectangleObservation(rectangle: initialRect)
        let request = VNTrackObjectRequest(detectedObjectObservation: observation) { [weak self] req, err in
            guard let self = self, let result = req.results?.first as? VNDetectedObjectObservation else { return }
            DispatchQueue.main.async {
                self.trackedFrame = result.boundingBox
                let isCentered = abs(result.boundingBox.midX - 0.5) < 0.1 && abs(result.boundingBox.midY - 0.5) < 0.1
                self.trackingStatus = isCentered ? .aligned : .locked
            }
        }
        // FIXED: Explicitly specify the enum type
        request.trackingLevel = VNRequestTrackingLevel.accurate
        
        videoQueue.async {
            self.currentTrackingRequest = request
            try? self.sequenceHandler.perform([request], on: image, orientation: .right)
        }
    }
    
    func updateTrackingFrame(manuallyNormalizedRect: CGRect, in image: CVImageBuffer) {
        DispatchQueue.main.async { self.trackedFrame = manuallyNormalizedRect }
        startTracking(in: image, initialRect: manuallyNormalizedRect)
    }
    
    func convertVisionRectToSwiftUI(_ visionRect: CGRect, previewLayer: AVCaptureVideoPreviewLayer, viewSize: CGSize) -> CGRect {
        let layerRect = previewLayer.layerRectConverted(fromMetadataOutputRect: visionRect)
        let scaleX = layerRect.width / previewLayer.bounds.width
        let scaleY = layerRect.height / previewLayer.bounds.height
        let x = (layerRect.origin.x / previewLayer.bounds.width) * viewSize.width
        let y = (layerRect.origin.y / previewLayer.bounds.height) * viewSize.height
        
        return CGRect(x: x, y: y, width: scaleX * viewSize.width, height: scaleY * viewSize.height)
    }
    
    func clearTracking() {
        DispatchQueue.main.async {
            self.trackedFrame = nil
            self.trackingStatus = .idle
        }
        currentTrackingRequest = nil
    }
}

// MARK: - AVCapturePhotoCaptureDelegate
extension CameraViewModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else { return }
        DispatchQueue.main.async {
            self.capturedImage = image
            self.showEditor = true
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate
extension CameraViewModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        
        if let request = currentTrackingRequest {
            try? sequenceHandler.perform([request], on: pixelBuffer, orientation: .right)
        }
    }
}
