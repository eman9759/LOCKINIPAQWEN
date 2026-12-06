import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import Photos

struct FilmEditorView: View {
    @EnvironmentObject var viewModel: CameraViewModel
    @Environment(\.dismiss) var dismiss

    @State private var look: FilmLook = .portra
    @State private var exposure = 0.0
    @State private var contrast = 0.0
    @State private var highlights = 0.0
    @State private var shadows = 0.0
    @State private var temperature = 0.0
    @State private var grain = 0.18
    @State private var vignette = 0.35
    @State private var border: BorderStyle = .none
    @State private var previewBase: CIImage?
    @State private var saving = false
    @State private var saveError: String?

    private let yellow = Color(hex: "#FFD60A")
    private static let ctx = CIContext(options: [.useSoftwareRenderer: false])

    enum FilmLook: String, CaseIterable {
        case portra = "Portra Warm", cinestill = "Cinestill 800T", chrome = "Fuji Chrome"
        case mono = "Classic B&W", noir = "Noir Deep", vintage = "Vintage Fade"
    }
    enum BorderStyle: String, CaseIterable {
        case none = "None", galleryWhite = "Gallery White", darkroomBlack = "Darkroom Black"
        case filmNegative = "Film Negative", exifSpecs = "EXIF Specs"
    }

    // MARK: CoreImage pipeline (pure — reused for preview and full-res export)
    private func applyLooks(to input: CIImage) -> CIImage {
        var img = input
        let effect: CIFilter
        switch look {
        case .portra: effect = CIFilter.photoEffectInstant()
        case .cinestill: effect = CIFilter.photoEffectProcess()
        case .chrome: effect = CIFilter.photoEffectChrome()
        case .mono: effect = CIFilter.photoEffectMono()
        case .noir: effect = CIFilter.photoEffectNoir()
        case .vintage: effect = CIFilter.photoEffectTransfer()
        }
        effect.setValue(img, forKey: kCIInputImageKey)
        img = effect.outputImage ?? img

        let temp = CIFilter.temperatureAndTint()
        temp.inputImage = img
        temp.neutral = CIVector(x: 6500, y: 0)
        temp.targetNeutral = CIVector(x: 6500 - temperature * 1800, y: 0)
        img = temp.outputImage ?? img

        let hs = CIFilter.highlightShadowAdjust()
        hs.inputImage = img
        hs.highlightAmount = Float(1.0 - highlights * 0.5)
        hs.shadowAmount = Float(shadows)
        img = hs.outputImage ?? img

        let cc = CIFilter.colorControls()
        cc.inputImage = img
        cc.brightness = Float(exposure * 0.35)
        cc.contrast = Float(1.0 + contrast)
        img = cc.outputImage ?? img

        if grain > 0.01, let noise = CIFilter.randomGenerator().outputImage {
            let mono = CIFilter.colorMonochrome()
            mono.inputImage = noise
            mono.color = CIColor(red: 0.5, green: 0.5, blue: 0.5)
            mono.intensity = 1
            let alpha = CIFilter.colorMatrix()
            alpha.inputImage = mono.outputImage ?? noise
            alpha.aVector = CIVector(x: 0, y: 0, z: 0, w: CGFloat(grain) * 0.4)
            let speckle = (alpha.outputImage ?? noise).cropped(to: img.extent)
            let blend = CIFilter.overlayBlendMode()
            blend.inputImage = speckle
            blend.backgroundImage = img
            img = blend.outputImage ?? img
        }

        if vignette > 0.01 {
            let v = CIFilter.vignette()
            v.inputImage = img
            v.radius = 1.6
            v.intensity = Float(vignette)
            img = v.outputImage ?? img
        }
        return img
    }

    private func render(_ ci: CIImage) -> UIImage? {
        guard let cg = Self.ctx.createCGImage(ci, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    // Live preview = downscaled CI render + the exact border that will be saved.
    private var exportPreview: UIImage? {
        guard let base = previewBase, let ui = render(applyLooks(to: base)) else { return nil }
        return renderBorder(around: ui)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                imageArea
                controls
                footer
            }
        }
        .onAppear(perform: makePreviewBase)
        .alert("Cannot Save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(saveError ?? "") }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("FILM LAB").font(.system(size: 15, weight: .heavy, design: .monospaced)).foregroundColor(yellow)
                Text("non-destructive · print borders").font(.system(size: 10, design: .monospaced)).foregroundColor(.white.opacity(0.45))
            }
            Spacer()
            Button { resetAll() } label: {
                Text("RESET").font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.8))
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
            }
            Button { viewModel.showEditor = false; dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white).frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.10)))
            }
        }
        .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 10)
    }

    private var imageArea: some View {
        ZStack {
            RadialGradient(colors: [yellow.opacity(0.07), .clear], center: .center, startRadius: 20, endRadius: 320)
            if let img = exportPreview {
                Image(uiImage: img).resizable().scaledToFit()
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .shadow(color: .black.opacity(0.8), radius: 18, y: 8)
            } else {
                ProgressView().tint(yellow)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
    }

    private var controls: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(FilmLook.allCases, id: \.self) { l in
                            let active = look == l
                            Button { withAnimation(.spring(response: 0.3)) { look = l } } label: {
                                Text(l.rawValue).font(.system(size: 12, weight: .bold, design: .monospaced))
                                    .foregroundColor(active ? .black : .white)
                                    .padding(.horizontal, 14).frame(height: 34)
                                    .background(Capsule().fill(active ? yellow : Color.white.opacity(0.10)))
                                    .overlay(Capsule().stroke(active ? .clear : Color.white.opacity(0.12), lineWidth: 1))
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                }
                VStack(spacing: 10) {
                    sliderRow("EXPOSURE", $exposure, -1...1) { String(format: "%+.2f", $0) }
                    sliderRow("CONTRAST", $contrast, -0.5...0.5) { String(format: "%+.2f", $0) }
                    sliderRow("HIGHLIGHTS", $highlights, -1...1) { String(format: "%+.2f", $0) }
                    sliderRow("SHADOWS", $shadows, -1...1) { String(format: "%+.2f", $0) }
                    sliderRow("TEMPERATURE", $temperature, -1...1) { String(format: "%+.2f", $0) }
                    sliderRow("GRAIN", $grain, 0...1) { String(format: "%.0f%%", $0 * 100) }
                    sliderRow("VIGNETTE", $vignette, 0...1.5) { String(format: "%.2f", $0) }
                }
                .padding(.horizontal, 18)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(BorderStyle.allCases, id: \.self) { b in
                            let active = border == b
                            Button { withAnimation(.spring(response: 0.3)) { border = b } } label: {
                                Text(b.rawValue).font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(active ? .black : .white.opacity(0.85))
                                    .padding(.horizontal, 13).frame(height: 32)
                                    .background(Capsule().fill(active ? yellow : Color.white.opacity(0.08)))
                                    .overlay(Capsule().stroke(active ? .clear : Color.white.opacity(0.14), lineWidth: 1))
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }
            .padding(.vertical, 12)
        }
        .frame(maxHeight: 330)
        .background(Color(white: 0.05))
        .overlay(Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1), alignment: .top)
    }

    private func sliderRow(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ fmt: @escaping (Double) -> String) -> some View {
        VStack(spacing: 3) {
            HStack {
                Text(title).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(.white.opacity(0.6))
                Spacer()
                Text(fmt(value.wrappedValue)).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundColor(yellow)
            }
            Slider(value: value, in: range).tint(yellow)
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Button { viewModel.showEditor = false; dismiss() } label: {
                Text("Cancel").font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(RoundedRectangle(cornerRadius: 25).fill(Color.white.opacity(0.08)))
            }
            Button { save() } label: {
                HStack(spacing: 8) {
                    if saving { ProgressView().tint(.black) }
                    Text(saving ? "Saving…" : "Save to Photos").font(.system(size: 15, weight: .heavy))
                }
                .foregroundColor(.black)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(RoundedRectangle(cornerRadius: 25).fill(yellow))
                .shadow(color: yellow.opacity(0.35), radius: 12, y: 4)
            }
            .disabled(saving)
        }
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 6)
        .background(Color(white: 0.05))
    }

    private func resetAll() {
        withAnimation(.spring(response: 0.35)) {
            look = .portra; exposure = 0; contrast = 0; highlights = 0; shadows = 0
            temperature = 0; grain = 0.18; vignette = 0.35; border = .none
        }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }

    private func makePreviewBase() {
        guard let src = viewModel.capturedImage else { return }
        let maxDim: CGFloat = 1200
        let scale = min(1, maxDim / max(src.size.width, src.size.height))
        let size = CGSize(width: src.size.width * scale, height: src.size.height * scale)
        let small = UIGraphicsImageRenderer(size: size).image { _ in
            src.draw(in: CGRect(origin: .zero, size: size))
        }
        previewBase = CIImage(image: small)
    }

    // MARK: Print borders — drawn into the saved bitmap, WYSIWYG with preview.
    private func renderBorder(around base: UIImage) -> UIImage {
        let w = base.size.width, h = base.size.height
        guard w > 0, h > 0 else { return base }
        switch border {
        case .none:
            return base
        case .galleryWhite, .darkroomBlack:
            let pad = w * 0.055, bottom = w * 0.11
            let size = CGSize(width: w + pad * 2, height: h + pad + bottom)
            let bg: UIColor = border == .galleryWhite ? .white : UIColor(white: 0.06, alpha: 1)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                bg.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
                base.draw(in: CGRect(x: pad, y: pad, width: w, height: h))
            }
        case .filmNegative:
            let rail = h * 0.075, side = w * 0.02
            let size = CGSize(width: w + side * 2, height: h + rail * 2)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                UIColor(red: 0.78, green: 0.38, blue: 0.10, alpha: 1).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                base.draw(in: CGRect(x: side, y: rail, width: w, height: h))
                UIColor.black.setFill()
                let holeW = w * 0.042, holeH = rail * 0.40, gap = w * 0.072
                var x = side + w * 0.30
                while x < w + side - holeW {
                    UIBezierPath(roundedRect: CGRect(x: x, y: rail * 0.30, width: holeW, height: holeH), cornerRadius: holeH * 0.25).fill()
                    UIBezierPath(roundedRect: CGRect(x: x, y: rail + h + rail * 0.30, width: holeW, height: holeH), cornerRadius: holeH * 0.25).fill()
                    x += gap
                }
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedSystemFont(ofSize: rail * 0.30, weight: .bold),
                    .foregroundColor: UIColor.black
                ]
                NSString(string: "LOCKON 400 · 24A").draw(at: CGPoint(x: side + w * 0.02, y: rail * 0.32), withAttributes: attrs)
            }
        case .exifSpecs:
            let pad = w * 0.045, band = w * 0.14
            let size = CGSize(width: w + pad * 2, height: h + pad + band)
            let info = viewModel.captureInfo
            return UIGraphicsImageRenderer(size: size).image { ctx in
                UIColor(white: 0.05, alpha: 1).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                base.draw(in: CGRect(x: pad, y: pad, width: w, height: h))
                let l1 = "\(info.focalLength)  ·  ISO \(info.iso)  ·  \(info.shutter)"
                let l2 = "\(info.date)   —   LOCKON"
                NSString(string: l1).draw(at: CGPoint(x: pad, y: h + pad + band * 0.20), withAttributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: w * 0.030, weight: .semibold),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.92)
                ])
                NSString(string: l2).draw(at: CGPoint(x: pad, y: h + pad + band * 0.58), withAttributes: [
                    .font: UIFont.monospacedSystemFont(ofSize: w * 0.024, weight: .regular),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.5)
                ])
            }
        }
    }

    private func save() {
        saving = true
        DispatchQueue.global(qos: .userInitiated).async {
            var final: UIImage?
            if let src = viewModel.capturedImage, let ci = CIImage(image: src) {
                let processed = applyLooks(to: ci)
                if let cg = Self.ctx.createCGImage(processed, from: processed.extent) {
                    final = renderBorder(around: UIImage(cgImage: cg))
                }
            }
            guard let image = final else {
                DispatchQueue.main.async { saving = false; saveError = "The image could not be rendered." }
                return
            }
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                guard status == .authorized else {
                    DispatchQueue.main.async { saving = false; saveError = "Allow “Add Photos” for LockOn in Settings → Privacy → Photos." }
                    return
                }
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                }) { success, error in
                    DispatchQueue.main.async {
                        saving = false
                        if success {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            viewModel.showEditor = false
                            dismiss()
                        } else {
                            saveError = error?.localizedDescription ?? "Save failed."
                        }
                    }
                }
            }
        }
    }
}
