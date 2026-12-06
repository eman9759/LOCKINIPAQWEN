import Foundation
import AVFoundation
import Vision
import CoreMotion
import SwiftUI
import Photos
import ImageIO

enum GuidanceCue: Equatable {
    case moveLeft, moveRight, moveUp, moveDown, zoomIn, stepBack, perfect
    var text: String {
        switch self {
        case .moveLeft: return "Move Left"
        case .moveRight: return "Move Right"
        case .moveUp: return "Move Up"
        case .moveDown: return "Move Down"
        case .zoomIn: return "Zoom In"
        case .stepBack: return "Step Back"
        case .perfect: return "Perfect"
        }
    }
    var symbol: String {
        switch self {
        case .moveLeft: return "arrow.left"
        case .moveRight: return "arrow.right"
        case .moveUp: return "arrow.up"
        case .moveDown: return "arrow.down"
        case .zoomIn: return "plus.magnifyingglass"
        case .stepBack: return "minus.magnifyingglass"
        case .perfect: return "checkmark"
        }
    }
}

struct CaptureInfo {
    var focalLength = "26mm"
    var iso = "100"
    var shutter = "1/125"
    var date = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .none)
}

class CameraViewModel: NSObject, ObservableObject {
    @Published var isSessionRunning = false
    @Published var zoomFactor: CGFloat = 1.0
    @Published var zoomPresets: [CGFloat] = [1]
    @Published var aspectRatio: AspectRatioPreset = .threeByFour
    @Published var showManualControls = false
    @Published var manualExposure = false
    @Published var shutterSpeed: Double = -7          // log2 seconds: -7 = 1/128s
    @Published var iso: Float = 100
    @Published var exposureBias: Float = 0
    @Published var flashMode: AVCaptureDevice.FlashMode = .off
    @Published var capturedImage: UIImage?
    @Published var captureInfo = CaptureInfo()
    @Published var showEditor = false
    @Published var trackedFrame: CGRect?
    @Published var trackingStatus: TrackingStatus = .idle
    @Published var guidance: GuidanceCue?
    @Published var pitchAngle: Double = 0
    @Published var viewSize: CGSize = .zero

    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let videoQueue = DispatchQueue(label: "com.lockon.vision", qos: .userInteractive)
    private let sequenceHandler = VNSequenceRequestHandler()

    // Accessed ONLY on videoQueue.
    private var currentTrackingRequest: VNTrackObjectRequest?
    private var lastObservation: VNDetectedObjectObservation?
    private var lastCue: GuidanceCue?
    private var pendingAutoFrame = false
    private var pendingManualRect: CGRect?
    private var afRatio: CGFloat = 0.75
    private var afScreenAspect: CGFloat = 9.0 / 19.5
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
        let types: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
        for t in types { if let d = AVCaptureDevice.default(t, for: .video, position: .back) { return d } }
        return nil
    }

    private func setupSession() {
        session.beginConfiguration()
        session.sessionPreset = .photo
        guard let camera = Self.bestBackCamera() else { session.commitConfiguration(); return }
        do {
            let input = try AVCaptureDeviceInput(device: camera)
            if session.canAddInput(input) { session.addInput(input) }
            if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            videoDataOutput.setSampleBufferDelegate(self, queue: videoQueue)
            videoDataOutput.alwaysDiscardsLateVideoFrames = true
            if session.canAddOutput(videoDataOutput) { session.addOutput(videoDataOutput) }

            // Portrait orientation for STILL capture — fixes landscape photos.
            if let c = photoOutput.connection(with: .video), c.isVideoOrientationSupported {
                c.videoOrientation = .portrait
            }

            // Display-zoom mapping: actual videoZoomFactor = display * multiplier.
            let switchOvers = camera.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
            zoomMultiplier = switchOvers.first ?? 1.0
            var presets: [CGFloat] = []
            if zoomMultiplier > 1 { presets.append(0.5) }
            presets.append(1); presets.append(2)
            if switchOvers.count > 1 { presets.append(3) }
            zoomPresets = presets

            try camera.lockForConfiguration()
            camera.videoZoomFactor = zoomMultiplier     // launch at display 1x (wide FOV)
            if camera.isExposureModeSupported(.continuousAutoExposure) { camera.exposureMode = .continuousAutoExposure }
            camera.unlockForConfiguration()
        } catch { print("Camera setup: \(error)") }
        session.commitConfiguration()
    }

    private func setupMotion() {
        motionManager.deviceMotionUpdateInterval = 0.1
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let data = data else { return }
            self?.pitchAngle = data.attitude.pitch * 180 / .pi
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
        } catch { print("Zoom: \(error)") }
    }

    /// Real exposure math. Auto mode keeps the preview bright; custom mode only
    /// engages when the user actually moves Shutter or ISO, with clamped durations.
    func applyManualSettings(to device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            if manualExposure {
                let seconds = pow(2.0, shutterSpeed)
                let lo = device.activeFormat.minExposureDuration.seconds
                let hi = device.activeFormat.maxExposureDuration.seconds
                let clamped = max(lo, min(seconds, hi))
                let duration = CMTimeMakeWithSeconds(clamped, preferredTimescale: 1_000_000)
                let isoClamped = max(device.activeFormat.minISO, min(iso, device.activeFormat.maxISO))
                device.setExposureModeCustom(duration: duration, iso: isoClamped, completionHandler: nil)
            } else {
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                device.setExposureTargetBias(exposureBias, completionHandler: nil)
            }
            device.unlockForConfiguration()
        } catch { print("Exposure: \(error)") }
    }

    func resetExposureToAuto() {
        manualExposure = false
        exposureBias = 0
        if let input = session.inputs.first as? AVCaptureDeviceInput {
            applyManualSettings(to: input.device)
        }
    }

    func capturePhoto() {
        if let c = photoOutput.connection(with: .video), c.isVideoOrientationSupported {
            c.videoOrientation = .portrait
        }
        let settings = AVCapturePhotoSettings()
        if photoOutput.supportedFlashModes.contains(flashMode) { settings.flashMode = flashMode }
        photoOutput.capturePhoto(with: settings, delegate: self)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    // MARK: - Stage 1: Auto Frame
    func requestAutoFrame() {
        // Snapshot main-thread state before hopping to videoQueue (no data races).
        let ratio = aspectRatio.value
        let size = viewSize
        let screenAspect = size.height > 0 ? size.width / size.height : 9.0 / 19.5
        DispatchQueue.main.async { self.trackingStatus = .searching; self.guidance = nil }
        videoQueue.async {
            self.afRatio = ratio; self.afScreenAspect = screenAspect; self.pendingAutoFrame = true
        }
    }

    /// Runs on videoQueue. Faces take priority over saliency so heads don't get cropped.
    private func runAutoFrame(on pixelBuffer: CVPixelBuffer) {
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        let faces = VNDetectFaceRectanglesRequest()
        try? sequenceHandler.perform([saliency, faces], on: pixelBuffer, orientation: .right)
        let faceRect = (faces.results?.first as? VNFaceObservation)?.boundingBox
        let salientRect = (saliency.results?.first as? VNSaliencyImageObservation)?.salientObjects?.first?.boundingBox
        guard let subject = faceRect ?? salientRect else {
            DispatchQueue.main.async { self.trackingStatus = .idle; self.guidance = nil }
            return
        }
        beginTracking(in: pixelBuffer, initialRect: composeFrame(around: subject))
    }

    /// Tight, subject-hugging composition: modest breathing room (1.22x / 1.15x),
    /// a small 16% floor and an 80% cap, then bias onto a thirds intersection.
    private func composeFrame(around subject: CGRect) -> CGRect {
        let ratioNorm = max(0.2, afRatio / max(afScreenAspect, 0.2))
        var w = max(subject.width * 1.22, 0.16)
        var h = w / ratioNorm
        if h < subject.height * 1.15 { h = subject.height * 1.15; w = h * ratioNorm }
        if w > 0.80 { w = 0.80; h = w / ratioNorm }
        if h > 0.80 { h = 0.80; w = h * ratioNorm }
        let fx: CGFloat = subject.midX >= 0.5 ? 2.0 / 3.0 : 1.0 / 3.0
        let fy: CGFloat = subject.midY >= 0.5 ? 2.0 / 3.0 : 1.0 / 3.0
        let x = max(0, min(subject.midX - fx * w, 1 - w))
        let y = max(0, min(subject.midY - fy * h, 1 - h))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - Stage 2: Lock & Track
    private func beginTracking(in pixelBuffer: CVPixelBuffer, initialRect: CGRect) {
        let observation = VNDetectedObjectObservation(boundingBox: initialRect)
        let request = VNTrackObjectRequest(detectedObjectObservation: observation) { [weak self] req, _ in
            guard let self, let result = req.results?.first as? VNDetectedObjectObservation else { return }
            self.lastObservation = result
            self.publishTracking(rect: result.boundingBox, cue: self.guidanceCue(for: result.boundingBox))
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

    /// Live - / + sizing from the overlay: rescale about the box center, clamp,
    /// and re-lock on the next frame so tracking continues at the new size.
    func adjustFrameSize(_ multiplier: CGFloat) {
        videoQueue.async {
            guard let base = self.lastObservation?.boundingBox ?? self.pendingManualRect else { return }
            let w = min(max(base.width * multiplier, 0.10), 0.92)
            let h = min(max(base.height * multiplier, 0.10), 0.92)
            let x = min(max(base.midX - w / 2, 0), 1 - w)
            let y = min(max(base.midY - h / 2, 0), 1 - h)
            self.pendingManualRect = CGRect(x: x, y: y, width: w, height: h)
        }
    }

    // MARK: - Stage 3: Guidance (simple math, no AI)
    /// Size is judged by the box's longest span, not area, so tight frames are
    /// accepted: 20%...68% of the screen is "well sized", below asks to zoom in,
    /// above asks to step back. Centering tolerance stays +/-5%.
    private func guidanceCue(for rect: CGRect) -> GuidanceCue {
        let span = max(rect.width, rect.height)
        let dx = rect.midX - 0.5, dy = rect.midY - 0.5
        if abs(dx) <= 0.05 && abs(dy) <= 0.05 && span >= 0.20 && span <= 0.68 { return .perfect }
        if span < 0.20 { return .zoomIn }
        if span > 0.68 { return .stepBack }
        if abs(dx) >= abs(dy) { return dx < 0 ? .moveLeft : .moveRight }
        return dy < 0 ? .moveDown : .moveUp
    }

    /// Called on videoQueue; hops to main for all published mutations.
    private func publishTracking(rect: CGRect, cue: GuidanceCue) {
        let becamePerfect = cue == .perfect && lastCue != .perfect
        lastCue = cue
        DispatchQueue.main.async {
            self.trackedFrame = rect
            self.trackingStatus = cue == .perfect ? .aligned : .locked
            self.guidance = cue
            if becamePerfect { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
    }

    func clearTracking() {
        DispatchQueue.main.async { self.trackedFrame = nil; self.trackingStatus = .idle; self.guidance = nil }
        videoQueue.async { self.currentTrackingRequest = nil; self.lastObservation = nil; self.lastCue = nil }
    }
}

// MARK: - AVCapturePhotoCaptureDelegate
extension CameraViewModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard let data = photo.fileDataRepresentation(), let raw = UIImage(data: data) else { return }

        // Bake EXIF orientation into an upright bitmap so CoreImage never rotates it.
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let upright = UIGraphicsImageRenderer(size: raw.size, format: format).image { _ in
            raw.draw(in: CGRect(origin: .zero, size: raw.size))
        }

        var info = CaptureInfo()
        let exif = photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any]

        // ISO comes from EXIF (ISOSpeedRatings array); resolvedSettings has no iso.
        if let isoValues = exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber],
           let first = isoValues.first {
            info.iso = "\(first.intValue)"
        }

        if let t = exif?[kCGImagePropertyExifExposureTime as String] as? NSNumber, t.doubleValue > 0 {
            let s = t.doubleValue
            info.shutter = s >= 1 ? String(format: "%.1fs", s) : "1/\(Int(round(1 / s)))"
        }

        if let f = exif?[kCGImagePropertyExifFocalLength as String] as? NSNumber {
            info.focalLength = "\(Int(f.doubleValue.rounded()))mm"
        }

        DispatchQueue.main.async {
            self.capturedImage = upright
            self.captureInfo = info
            self.showEditor = true
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate (videoQueue-confined state only)
extension CameraViewModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if let manual = pendingManualRect {
            pendingManualRect = nil
            beginTracking(in: pixelBuffer, initialRect: manual)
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
