import Foundation
import AVFoundation
import Vision
import CoreMotion
import SwiftUI
import Photos

class CameraViewModel: NSObject, ObservableObject {
    // MARK: - Published Properties (mutated on main thread only)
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
    @Published var trackedFrame: CGRect?          // Vision normalized space (bottom-left origin)
    @Published var trackingStatus: TrackingStatus = .idle
    @Published var pitchAngle: Double = 0.0

    // MARK: - AVFoundation
    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let videoQueue = DispatchQueue(label: "com.lockon.visionqueue", qos: .userInteractive)
    private let sequenceHandler = VNSequenceRequestHandler()

    // Accessed ONLY on videoQueue — no data races.
    private var currentTrackingRequest: VNTrackObjectRequest?
    private var lastObservation: VNDetectedObjectObservation?
    private var pendingAutoFrame = false
    private var pendingManualRect: CGRect?

    private let motionManager = CMMotionManager()

    enum AspectRatioPreset: String, CaseIterable {
        case threeByFour = "3:4", fourByFive = "4:5", oneByOne = "1:1", nineBySixteen = "9:16"
        var value: CGFloat {
            switch self {
            case .threeByFour: return 3.0 / 4.0
            case .fourByFive: return 4.0 / 5.0
            case .oneByOne: return 1.0
            case .nineBySixteen: return 9.0 / 16.0
            }
        }
    }

    enum TrackingStatus { case idle, searching, locked, aligned }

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
        } catch {
            print("Camera setup error: \(error)")
        }
        session.commitConfiguration()
    }

    private func setupMotion() {
        motionManager.deviceMotionUpdateInterval = 0.1
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let data = data else { return }
            self?.pitchAngle = data.attitude.pitch * (180.0 / .pi)
        }
    }

    func startSession() {
        guard !session.isRunning else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            self.session.startRunning()
            DispatchQueue.main.async { self.isSessionRunning = true }
        }
    }

    func stopSession() {
        guard session.isRunning else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            self.session.stopRunning()
            DispatchQueue.main.async { self.isSessionRunning = false }
        }
    }

    func setZoom(_ factor: CGFloat, device: AVCaptureDevice?) {
        guard let device = device else { return }
        do {
            try device.lockForConfiguration()
            let clamped = max(1.0, min(factor, device.activeFormat.videoMaxZoomFactor))
            device.videoZoomFactor = clamped
            device.unlockForConfiguration()
            DispatchQueue.main.async { self.zoomFactor = clamped }
        } catch { print("Zoom error: \(error)") }
    }

    func applyManualSettings(to device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            if device.isExposureModeSupported(.custom) {
                let duration = device.activeFormat.minExposureDuration
                let clampedISO = max(device.activeFormat.minISO, min(iso, device.activeFormat.maxISO))
                device.setExposureModeCustom(duration: duration, iso: clampedISO, completionHandler: nil)
                device.setExposureTargetBias(exposureBias, completionHandler: nil)
            }
            device.unlockForConfiguration()
        } catch { print("Manual settings error: \(error)") }
    }

    func capturePhoto() {
        let settings = AVCapturePhotoSettings()
        // RUNTIME SAFETY: setting an unsupported flash mode raises an ObjC exception (e.g. iPads).
        if photoOutput.supportedFlashModes.contains(flashMode) {
            settings.flashMode = flashMode
        }
        photoOutput.capturePhoto(with: settings, delegate: self)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    // MARK: - Auto Frame (called from UI; executed on the next video frame)
    func requestAutoFrame() {
        DispatchQueue.main.async { self.trackingStatus = .searching }
        videoQueue.async { self.pendingAutoFrame = true }
    }

    /// Runs on videoQueue. Synchronous perform + reading `.results` avoids weak-self
    /// completion-handler gymnastics entirely. Faces take priority, saliency is fallback.
    private func runAutoFrame(on pixelBuffer: CVPixelBuffer) {
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        let faces = VNDetectFaceRectanglesRequest()
        try? sequenceHandler.perform([saliency, faces], on: pixelBuffer, orientation: .right)

        let faceRect = (faces.results?.first as? VNFaceObservation)?.boundingBox
        // VNSaliencyImageObservation exposes salientObjects: [VNRectangleObservation]?
        let salientRect = (saliency.results?.first as? VNSaliencyImageObservation)?
            .salientObjects?.first?.boundingBox

        guard let rect = faceRect ?? salientRect else {
            DispatchQueue.main.async { self.trackingStatus = .idle }
            return
        }

        DispatchQueue.main.async {
            self.trackedFrame = rect
            self.trackingStatus = .locked
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        }
        beginTracking(in: pixelBuffer, initialRect: rect)
    }

    /// Runs on videoQueue. The ONLY correct way to seed VNTrackObjectRequest is
    /// VNDetectedObjectObservation(boundingBox:) — there is no "VNTrackedRect*" class.
    private func beginTracking(in pixelBuffer: CVPixelBuffer, initialRect: CGRect) {
        let observation = VNDetectedObjectObservation(boundingBox: initialRect)
        let request = VNTrackObjectRequest(detectedObjectObservation: observation) { [weak self] req, _ in
            guard let self = self,
                  let result = req.results?.first as? VNDetectedObjectObservation else { return }
            // Completion fires synchronously on videoQueue during perform().
            self.lastObservation = result
            DispatchQueue.main.async {
                self.trackedFrame = result.boundingBox
                let centered = abs(result.boundingBox.midX - 0.5) < 0.1
                            && abs(result.boundingBox.midY - 0.5) < 0.1
                self.trackingStatus = centered ? .aligned : .locked
            }
        }
        request.trackingLevel = VNRequestTrackingLevel.accurate
        currentTrackingRequest = request
        lastObservation = observation
        try? sequenceHandler.perform([request], on: pixelBuffer, orientation: .right)
    }

    /// Manual drag-to-lock entry point (normalized Vision-space rect).
    func updateTrackingFrame(manuallyNormalizedRect: CGRect) {
        DispatchQueue.main.async {
            self.trackedFrame = manuallyNormalizedRect
            self.trackingStatus = .locked
        }
        videoQueue.async { self.pendingManualRect = manuallyNormalizedRect }
    }

    func clearTracking() {
        DispatchQueue.main.async {
            self.trackedFrame = nil
            self.trackingStatus = .idle
        }
        videoQueue.async {
            self.currentTrackingRequest = nil
            self.lastObservation = nil
        }
    }

    /// Helper kept for pixel-perfect mapping via the preview layer when needed.
    func convertVisionRectToSwiftUI(_ visionRect: CGRect, previewLayer: AVCaptureVideoPreviewLayer, viewSize: CGSize) -> CGRect {
        let layerRect = previewLayer.layerRectConverted(fromMetadataOutputRect: visionRect)
        guard previewLayer.bounds.width > 0, previewLayer.bounds.height > 0 else { return .zero }
        return CGRect(
            x: layerRect.origin.x / previewLayer.bounds.width * viewSize.width,
            y: layerRect.origin.y / previewLayer.bounds.height * viewSize.height,
            width: layerRect.width / previewLayer.bounds.width * viewSize.width,
            height: layerRect.height / previewLayer.bounds.height * viewSize.height
        )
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

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate (all state below is videoQueue-confined)
extension CameraViewModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        if let manualRect = pendingManualRect {
            pendingManualRect = nil
            beginTracking(in: pixelBuffer, initialRect: manualRect)
            return
        }
        if pendingAutoFrame {
            pendingAutoFrame = false
            runAutoFrame(on: pixelBuffer)
            return
        }
        if let request = currentTrackingRequest {
            // Feed the previous frame's result back in for stable sequence tracking.
            if let last = lastObservation { request.inputObservation = last }
            try? sequenceHandler.perform([request], on: pixelBuffer, orientation: .right)
        }
    }
}
