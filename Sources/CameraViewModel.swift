import Foundation
import AVFoundation
import Vision
import CoreMotion
import SwiftUI
import Photos

// Stage 3 cues — pure geometry comparing the tracked box to screen center. No AI.
enum GuidanceCue: Equatable {
    case moveLeft, moveRight, moveUp, moveDown, zoomIn, stepBack, perfect

    var text: String {
        switch self {
        case .moveLeft:  return "Move Left"
        case .moveRight: return "Move Right"
        case .moveUp:    return "Move Up"
        case .moveDown:  return "Move Down"
        case .zoomIn:    return "Zoom In"
        case .stepBack:  return "Step Back"
        case .perfect:   return "Perfect"
        }
    }

    var symbol: String {
        switch self {
        case .moveLeft:  return "arrow.left"
        case .moveRight: return "arrow.right"
        case .moveUp:    return "arrow.up"
        case .moveDown:  return "arrow.down"
        case .zoomIn:    return "plus.magnifyingglass"
        case .stepBack:  return "minus.magnifyingglass"
        case .perfect:   return "checkmark"
        }
    }
}

class CameraViewModel: NSObject, ObservableObject {
    // MARK: - Published (mutated on main thread only)
    @Published var isSessionRunning = false
    @Published var zoomFactor: CGFloat = 1.0          // DISPLAY zoom: 1x = wide lens FOV
    @Published var zoomPresets: [CGFloat] = [1]
    @Published var aspectRatio: AspectRatioPreset = .threeByFour
    @Published var showManualControls = false
    @Published var shutterSpeed: Double = 1.0
    @Published var iso: Float = 100.0
    @Published var exposureBias: Float = 0.0
    @Published var flashMode: AVCaptureDevice.FlashMode = .off
    @Published var capturedImage: UIImage?
    @Published var showEditor = false
    @Published var trackedFrame: CGRect?              // Vision normalized space (bottom-left origin)
    @Published var trackingStatus: TrackingStatus = .idle
    @Published var guidance: GuidanceCue?
    @Published var pitchAngle: Double = 0.0
    @Published var viewSize: CGSize = .zero           // reported by the overlay's GeometryReader

    // MARK: - AVFoundation
    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let videoQueue = DispatchQueue(label: "com.lockon.visionqueue", qos: .userInteractive)
    private let sequenceHandler = VNSequenceRequestHandler()

    // Accessed ONLY on videoQueue.
    private var currentTrackingRequest: VNTrackObjectRequest?
    private var lastObservation: VNDetectedObjectObservation?
    private var lastCue: GuidanceCue?
    private var pendingAutoFrame = false
    private var pendingManualRect: CGRect?
    private var afRatio: CGFloat = 0.75
    private var afScreenAspect: CGFloat = 9.0 / 19.5

    // Virtual-device zoom mapping: actual videoZoomFactor = displayZoom * multiplier.
    // On a dual/triple camera the first switch-over factor is 2.0 (wide engages there),
    // so display 0.5x -> actual 1.0 (ultra-wide), display 1x -> actual 2.0 (wide).
    private var zoomMultiplier: CGFloat = 1.0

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

    // Prefer virtual multi-lens devices so zoom can reach the ultra-wide (0.5x).
    private static func bestBackCamera() -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera
        ]
        for type in types {
            if let device = AVCaptureDevice.default(type, for: .video, position: .back) {
                return device
            }
        }
        return nil
    }

    private func setupSession() {
        session.beginConfiguration()
        session.sessionPreset = .photo

        guard let camera = Self.bestBackCamera() else { return }

        do {
            let input = try AVCaptureDeviceInput(device: camera)
            if session.canAddInput(input) { session.addInput(input) }
            if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }

            videoDataOutput.setSampleBufferDelegate(self, queue: videoQueue)
            videoDataOutput.alwaysDiscardsLateVideoFrames = true
            if session.canAddOutput(videoDataOutput) { session.addOutput(videoDataOutput) }

            // Build display-zoom mapping + adaptive preset pills from the physical lenses.
            let switchOvers = camera.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
            zoomMultiplier = switchOvers.first ?? 1.0

            var presets: [CGFloat] = []
            if zoomMultiplier > 1.0 { presets.append(0.5) }   // ultra-wide exists
            presets.append(1)
            presets.append(2)
            if switchOvers.count > 1 { presets.append(3) }    // telephoto exists
            zoomPresets = presets

            // Launch at display 1x (wide FOV), not the ultra-wide default of actual 1.0.
            try camera.lockForConfiguration()
            camera.videoZoomFactor = zoomMultiplier
            camera.unlockForConfiguration()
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

    /// Takes DISPLAY zoom (0.5, 1, 2, 3). Converts to the virtual device's actual scale.
    func setZoom(_ display: CGFloat) {
        guard let input = session.inputs.first as? AVCaptureDeviceInput else { return }
        let device = input.device
        do {
            try device.lockForConfiguration()
            let actual = max(1.0, min(display * zoomMultiplier, device.activeFormat.videoMaxZoomFactor))
            device.videoZoomFactor = actual
            device.unlockForConfiguration()
            DispatchQueue.main.async { self.zoomFactor = actual / self.zoomMultiplier }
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
        if photoOutput.supportedFlashModes.contains(flashMode) {
            settings.flashMode = flashMode
        }
        photoOutput.capturePhoto(with: settings, delegate: self)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    // MARK: - Stage 1: Auto Frame
    func requestAutoFrame() {
        // Snapshot main-thread state before hopping to videoQueue (no data races).
        let ratio = aspectRatio.value
        let size = viewSize
        let screenAspect = size.height > 0 ? size.width / size.height : 9.0 / 19.5
        DispatchQueue.main.async {
            self.trackingStatus = .searching
            self.guidance = nil
        }
        videoQueue.async {
            self.afRatio = ratio
            self.afScreenAspect = screenAspect
            self.pendingAutoFrame = true
        }
    }

    /// Runs on videoQueue. Faces take priority over saliency so heads don't get cropped.
    private func runAutoFrame(on pixelBuffer: CVPixelBuffer) {
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        let faces = VNDetectFaceRectanglesRequest()
        try? sequenceHandler.perform([saliency, faces], on: pixelBuffer, orientation: .right)

        let faceRect = (faces.results?.first as? VNFaceObservation)?.boundingBox
        let salientRect = (saliency.results?.first as? VNSaliencyImageObservation)?
            .salientObjects?.first?.boundingBox

        guard let subject = faceRect ?? salientRect else {
            DispatchQueue.main.async {
                self.trackingStatus = .idle
                self.guidance = nil
            }
            return
        }

        let composed = composeFrame(around: subject)
        beginTracking(in: pixelBuffer, initialRect: composed)
    }

    /// Rule-of-thirds padding: expand the subject box to the chosen aspect ratio,
    /// then bias the subject toward a thirds intersection inside the frame.
    private func composeFrame(around subject: CGRect) -> CGRect {
        // Convert the pixel W:H preset into normalized-unit ratio (screen isn't square).
        let ratioNorm = max(0.2, afRatio / max(afScreenAspect, 0.2))

        var w = max(subject.width * 1.6, 0.30)     // breathing room around subject
        var h = w / ratioNorm
        if h < subject.height * 1.4 {
            h = subject.height * 1.4
            w = h * ratioNorm
        }
        if w > 0.95 { w = 0.95; h = w / ratioNorm }
        if h > 0.95 { h = 0.95; w = h * ratioNorm }

        // Subject sits on the thirds intersection nearest its current screen half,
        // rather than dead-center. (Vision space: y grows upward.)
        let fx: CGFloat = subject.midX >= 0.5 ? 2.0 / 3.0 : 1.0 / 3.0
        let fy: CGFloat = subject.midY >= 0.5 ? 2.0 / 3.0 : 1.0 / 3.0
        var x = subject.midX - fx * w
        var y = subject.midY - fy * h
        x = max(0, min(x, 1 - w))
        y = max(0, min(y, 1 - h))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - Stage 2: Lock & Track
    private func beginTracking(in pixelBuffer: CVPixelBuffer, initialRect: CGRect) {
        let observation = VNDetectedObjectObservation(boundingBox: initialRect)
        let request = VNTrackObjectRequest(detectedObjectObservation: observation) { [weak self] req, _ in
            guard let self = self,
                  let result = req.results?.first as? VNDetectedObjectObservation else { return }
            self.lastObservation = result
            self.publishTracking(rect: result.boundingBox,
                                 cue: self.guidanceCue(for: result.boundingBox))
        }
        request.trackingLevel = VNRequestTrackingLevel.accurate
        currentTrackingRequest = request
        lastObservation = observation
        publishTracking(rect: initialRect, cue: guidanceCue(for: initialRect))
        try? sequenceHandler.perform([request], on: pixelBuffer, orientation: .right)
    }

    /// Manual drag/resize re-lock entry point (normalized Vision-space rect).
    func updateTrackingFrame(manuallyNormalizedRect: CGRect) {
        videoQueue.async { self.pendingManualRect = manuallyNormalizedRect }
    }

    // MARK: - Stage 3: Guidance (simple math, no AI)
    private func guidanceCue(for rect: CGRect) -> GuidanceCue {
        let area = rect.width * rect.height
        let dx = rect.midX - 0.5
        let dy = rect.midY - 0.5
        let centered = abs(dx) <= 0.05 && abs(dy) <= 0.05      // ±5% tolerance
        let sizeOK = area >= 0.30 && area <= 0.85              // 30%...85% of screen

        if centered && sizeOK { return .perfect }
        if area < 0.30 { return .zoomIn }
        if area > 0.85 { return .stepBack }
        if abs(dx) >= abs(dy) { return dx < 0 ? .moveLeft : .moveRight }
        // Vision y is bottom-left origin: low midY = subject low in frame -> tilt down.
        return dy < 0 ? .moveDown : .moveUp
    }

    /// Called on videoQueue; hops to main for all published mutations.
    private func publishTracking(rect: CGRect, cue: GuidanceCue) {
        let becamePerfect = (cue == .perfect && lastCue != .perfect)
        lastCue = cue
        DispatchQueue.main.async {
            self.trackedFrame = rect
            self.trackingStatus = (cue == .perfect) ? .aligned : .locked
            self.guidance = cue
            if becamePerfect {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
    }

    func clearTracking() {
        DispatchQueue.main.async {
            self.trackedFrame = nil
            self.trackingStatus = .idle
            self.guidance = nil
        }
        videoQueue.async {
            self.currentTrackingRequest = nil
            self.lastObservation = nil
            self.lastCue = nil
        }
    }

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

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate (videoQueue-confined state only)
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
            if let last = lastObservation { request.inputObservation = last }
            try? sequenceHandler.perform([request], on: pixelBuffer, orientation: .right)
        }
    }
}
