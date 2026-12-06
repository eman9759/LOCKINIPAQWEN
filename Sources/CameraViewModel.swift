import Foundation
import AVFoundation
import Vision
import CoreMotion
import SwiftUI
import Photos

@MainActor
class CameraViewModel: NSObject, ObservableObject {
    // MARK: - Published Properties
    @Published var isSessionRunning = false
    @Published var zoomFactor: CGFloat = 1.0
    @Published var aspectRatio: AspectRatioPreset = .fourByThree
    @Published var showManualControls = false
    @Published var shutterSpeed: Double = 1.0 // Multiplier of default
    @Published var iso: Float = 100.0
    @Published var exposureBias: Float = 0.0
    @Published var flashMode: AVCaptureDevice.FlashMode = .off
    @Published var capturedImage: UIImage?
    @Published var showEditor = false
    
    // Tracking & AI
    @Published var trackedFrame: CGRect? // Normalized 0-1 coordinates
    @Published var trackingStatus: TrackingStatus = .idle
    @Published var pitchAngle: Double = 0.0 // For spirit level
    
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
            
            // Configure initial manual control capabilities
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
            // Pitch is rotation around X-axis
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
            isSessionRunning = false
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
            zoomFactor = clampedZoom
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
            device.flashMode = flashMode
            device.unlockForConfiguration()
        } catch {
            print("Manual settings error: \(error)")
        }
    }
    
    func capturePhoto() {
        let settings = AVCapturePhotoSettings()
        settings.flashMode = flashMode
        // Optional: ProRAW toggle logic could go here if availableRawPhotoPixelFormatTypes is not empty
        photoOutput.capturePhoto(with: settings, delegate: self)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
    
    // MARK: - Vision & Tracking
    func runAutoFrame(on image: CVImageBuffer, previewLayer: AVCaptureVideoPreviewLayer, viewSize: CGSize) {
        trackingStatus = .searching
        let request = VNGenerateAttentionBasedSaliencyImageRequest { [weak self] req, err in
            guard let self = self, let result = req.results?.first as? VNSaliencyImageObservation else { return }
            
            // Convert Vision rect (bottom-left origin) to SwiftUI rect (top-left origin)
            let visionRect = result.boundingBox
            let swiftUIRect = self.convertVisionRectToSwiftUI(visionRect, previewLayer: previewLayer, viewSize: viewSize)
            
            DispatchQueue.main.async {
                self.trackedFrame = visionRect // Store normalized for tracking
                self.trackingStatus = .locked
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                self.startTracking(in: image, initialRect: visionRect)
            }
        }
        
        try? sequenceHandler.perform([request], on: image, orientation: .right)
    }
    
    func startTracking(in image: CVImageBuffer, initialRect: CGRect) {
        let observation = VNTrackedRectObservation(rectangle: initialRect)
        let request = VNTrackObjectRequest(detectedObjectObservation: observation) { [weak self] req, err in
            guard let self = self, let result = req.results?.first as? VNDetectedObjectObservation else { return }
            DispatchQueue.main.async {
                self.trackedFrame = result.boundingBox
                // Simple alignment logic: check if center is near screen center
                let isCentered = abs(result.boundingBox.midX - 0.5) < 0.1 && abs(result.boundingBox.midY - 0.5) < 0.1
                self.trackingStatus = isCentered ? .aligned : .locked
            }
        }
        request.trackingLevel = .accurate
        self.currentTrackingRequest = request
        
        // Run tracking on subsequent frames
        videoQueue.async {
            try? self.sequenceHandler.perform([request], on: image, orientation: .right)
        }
    }
    
    func updateTrackingFrame(manuallyNormalizedRect: CGRect, in image: CVImageBuffer) {
        self.trackedFrame = manuallyNormalizedRect
        startTracking(in: image, initialRect: manuallyNormalizedRect)
    }
    
    // MARK: - Coordinate Conversion
    /// Converts Vision's bottom-left normalized rect to SwiftUI's top-left normalized rect relative to the view.
    func convertVisionRectToSwiftUI(_ visionRect: CGRect, previewLayer: AVCaptureVideoPreviewLayer, viewSize: CGSize) -> CGRect {
        // 1. Convert normalized Vision rect to layer coordinates
        let layerRect = previewLayer.layerRectConverted(fromMetadataOutputRect: visionRect)
        
        // 2. Normalize layer coordinates to the SwiftUI view size
        let scaleX = layerRect.width / previewLayer.bounds.width
        let scaleY = layerRect.height / previewLayer.bounds.height
        let x = (layerRect.origin.x / previewLayer.bounds.width) * viewSize.width
        let y = (layerRect.origin.y / previewLayer.bounds.height) * viewSize.height
        
        return CGRect(x: x, y: y, width: scaleX * viewSize.width, height: scaleY * viewSize.height)
    }
    
    func clearTracking() {
        trackedFrame = nil
        trackingStatus = .idle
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
    func captureOutput(_ output: AVCaptureVideoDataOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        
        // If actively tracking, update the tracking request
        if trackingStatus == .locked || trackingStatus == .aligned, let request = currentTrackingRequest {
            try? sequenceHandler.perform([request], on: pixelBuffer, orientation: .right)
        }
    }
}
