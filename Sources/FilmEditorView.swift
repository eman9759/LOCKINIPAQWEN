import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import Photos

struct FilmEditorView: View {
    @EnvironmentObject var viewModel: CameraViewModel
    @Environment(\.dismiss) var dismiss

    @State private var selectedLook: FilmLook = .portra
    @State private var exposure: Double = 0
    @State private var contrast: Double = 0
    @State private var borderStyle: BorderStyle = .none

    enum FilmLook: String, CaseIterable {
        case portra = "Portra Warm"
        case cinestill = "Cinestill Halation"
        case mono = "Classic B&W"
        case vintage = "Vintage Fade"
    }

    enum BorderStyle: String, CaseIterable {
        case none = "None"
        case galleryWhite = "Gallery White"
        case darkroomBlack = "Darkroom Black"
        case exifSpecs = "EXIF Specs"
    }

    // MARK: - Non-destructive CoreImage pipeline
    // Each render rebuilds the filter chain from the ORIGINAL captured image,
    // so adjustments never stack destructively.
    var processedImage: UIImage? {
        guard let inputImage = viewModel.capturedImage,
              let ciImage = CIImage(image: inputImage) else { return nil }

        let context = CIContext()
        var currentImage = ciImage

        // 1. Film look (built-in CIFilter photo effects)
        switch selectedLook {
        case .portra:
            let filter = CIFilter.photoEffectInstant()
            filter.inputImage = currentImage
            currentImage = filter.outputImage ?? currentImage
        case .cinestill:
            let filter = CIFilter.photoEffectProcess()
            filter.inputImage = currentImage
            currentImage = filter.outputImage ?? currentImage
        case .mono:
            let filter = CIFilter.photoEffectMono()
            filter.inputImage = currentImage
            currentImage = filter.outputImage ?? currentImage
        case .vintage:
            let filter = CIFilter.photoEffectTransfer()
            filter.inputImage = currentImage
            currentImage = filter.outputImage ?? currentImage
        }

        // 2. Exposure / Contrast adjustments
        let colorControls = CIFilter.colorControls()
        colorControls.inputImage = currentImage
        colorControls.brightness = Float(exposure)
        colorControls.contrast = Float(1.0 + contrast)
        currentImage = colorControls.outputImage ?? currentImage

        // 3. Vignette
        let vignette = CIFilter.vignette()
        vignette.inputImage = currentImage
        vignette.radius = 2.0
        vignette.intensity = 0.8
        currentImage = vignette.outputImage ?? currentImage

        guard let cgImage = context.createCGImage(currentImage, from: currentImage.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack {
                // Image Preview
                ZStack {
                    if let img = processedImage {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .overlay(borderOverlay)
                    }
                }
                .frame(maxHeight: .infinity)

                // Controls
                VStack(spacing: 16) {
                    // Look Picker
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(FilmLook.allCases, id: \.self) { look in
                                Button(action: { selectedLook = look }) {
                                    Text(look.rawValue)
                                        .font(.caption.bold().monospaced())
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(selectedLook == look ? Color(hex: "#FFD60A") : Color.white.opacity(0.2))
                                        .foregroundColor(selectedLook == look ? .black : .white)
                                        .cornerRadius(20)
                                }
                            }
                        }
                        .padding(.horizontal)
                    }

                    // Sliders
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Exposure").font(.caption.monospaced()).foregroundColor(.gray)
                        Slider(value: $exposure, in: -1...1)
                        Text("Contrast").font(.caption.monospaced()).foregroundColor(.gray)
                        Slider(value: $contrast, in: -0.5...0.5)
                    }
                    .padding(.horizontal)

                    // Border Picker
                    Picker("Border", selection: $borderStyle) {
                        ForEach(BorderStyle.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)

                    // Actions
                    HStack(spacing: 20) {
                        Button("Cancel") {
                            viewModel.showEditor = false
                            dismiss()
                        }
                        .foregroundColor(.white)

                        Button("Save to Photos") {
                            saveToPhotos()
                        }
                        .font(.headline)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(Color(hex: "#FFD60A"))
                        .foregroundColor(.black)
                        .cornerRadius(30)
                    }
                    .padding(.bottom, 10)
                }
                .padding(.top, 20)
                .background(Color.black.opacity(0.8))
            }
        }
    }

    // MARK: - Print Border Overlays
    @ViewBuilder
    var borderOverlay: some View {
        Group {
            if borderStyle == .galleryWhite {
                Rectangle().fill(Color.white).padding(-20)
            } else if borderStyle == .darkroomBlack {
                Rectangle().fill(Color.black).padding(-20)
            } else if borderStyle == .exifSpecs {
                VStack {
                    Spacer()
                    HStack {
                        Text("35mm • ISO \(Int(viewModel.iso)) • 1/125")
                            .font(.caption2.monospaced())
                            .foregroundColor(.white)
                            .padding(8)
                            .background(Color.black.opacity(0.7))
                        Spacer()
                    }
                    .padding(.bottom, 10)
                    .padding(.leading, 20)
                }
            }
        }
    }

    // MARK: - Save
    // CRITICAL: uses .addOnly because project.yml only declares
    // NSPhotoLibraryAddUsageDescription. Requesting read-write access
    // without NSPhotoLibraryUsageDescription would crash at runtime.
    func saveToPhotos() {
        guard let img = processedImage else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized else { return }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: img)
            }) { success, _ in
                guard success else { return }
                DispatchQueue.main.async {
                    viewModel.showEditor = false
                    dismiss()
                }
            }
        }
    }
}
