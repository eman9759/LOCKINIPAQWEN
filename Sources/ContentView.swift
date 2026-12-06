import SwiftUI
import AVFoundation

func shutterLabel(_ v: Double) -> String {
    let s = pow(2.0, v)
    return s >= 1 ? String(format: "%.1fs", s) : "1/\(Int(round(1 / s)))"
}

struct ContentView: View {
    @EnvironmentObject var viewModel: CameraViewModel

    var body: some View {
        ZStack {
            CameraPreviewView().ignoresSafeArea()
                .onAppear { viewModel.startSession() }
                .onDisappear { viewModel.stopSession() }

            // Full-bleed aspect mask — ignores safe area so no live feed leaks
            // above the top bar or below the home indicator.
            GeometryReader { geo in
                let target = min(geo.size.height, geo.size.width / viewModel.aspectRatio.value)
                let bar = max(0, (geo.size.height - target) / 2)
                VStack(spacing: 0) {
                    Color.black.opacity(0.88).frame(height: bar)
                    Color.clear.frame(height: target)
                    Color.black.opacity(0.88).frame(height: bar)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            PoseOverlayView()
            FrameOverlayView()

            VStack(spacing: 0) {
                topBar.padding(.horizontal, 16).padding(.top, 6)
                Spacer()
                if viewModel.showManualControls { manualStrip.padding(.bottom, 14) }
                bottomBar.padding(.bottom, 8)
            }

            if viewModel.showEditor {
                FilmEditorView().transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: viewModel.showManualControls)
        .animation(.spring(response: 0.4), value: viewModel.showEditor)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { viewModel.showManualControls.toggle() } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(viewModel.showManualControls ? .black : .white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(viewModel.showManualControls ? Color(hex: "#FFD60A") : Color.black.opacity(0.45)))
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(viewModel.zoomPresets, id: \.self) { z in
                    let active = abs(viewModel.zoomFactor - z) < 0.05
                    Button {
                        viewModel.setZoom(z)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        Text(z == z.rounded() ? "\(Int(z))x" : String(format: "%.1fx", z))
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(active ? .black : .white)
                            .frame(width: 42, height: 32)
                            .background(Capsule().fill(active ? Color(hex: "#FFD60A") : Color.black.opacity(0.45)))
                    }
                }
            }
            Spacer()
            Menu {
                ForEach(CameraViewModel.AspectRatioPreset.allCases, id: \.self) { r in
                    Button(r.rawValue) { viewModel.aspectRatio = r }
                }
            } label: {
                Text(viewModel.aspectRatio.rawValue)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
            }
        }
    }

    private var manualStrip: some View {
        VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 26) {
                    ManualControl(label: "SHUTTER", value: Binding(
                        get: { viewModel.shutterSpeed },
                        set: { viewModel.shutterSpeed = $0; viewModel.manualExposure = true; applyExposure() }
                    ), range: -10...0, display: shutterLabel)
                    ManualControl(label: "ISO", value: Binding(
                        get: { Double(viewModel.iso) },
                        set: { viewModel.iso = Float($0); viewModel.manualExposure = true; applyExposure() }
                    ), range: 50...3200, display: { "\(Int($0))" })
                    ManualControl(label: "EV", value: Binding(
                        get: { Double(viewModel.exposureBias) },
                        set: { viewModel.exposureBias = Float($0); applyExposure() }
                    ), range: -2...2, step: 0.5, display: { String(format: "%+.1f", $0) })
                }
                .padding(.horizontal, 18)
            }
            HStack(spacing: 8) {
                Button {
                    viewModel.resetExposureToAuto()
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                } label: {
                    Text(viewModel.manualExposure ? "AUTO" : "AUTO ✓")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(viewModel.manualExposure ? .white : .black)
                        .padding(.horizontal, 12).frame(height: 28)
                        .background(Capsule().fill(viewModel.manualExposure ? Color.white.opacity(0.14) : Color.green))
                }
                Spacer()
                ForEach([0, 1, 2], id: \.self) { i in
                    let mode: AVCaptureDevice.FlashMode = [.off, .auto, .on][i]
                    let active = viewModel.flashMode == mode
                    Button { viewModel.flashMode = mode } label: {
                        Text(["OFF", "AUTO", "ON"][i])
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(active ? .black : .white.opacity(0.8))
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(Capsule().fill(active ? Color(hex: "#FFD60A") : Color.white.opacity(0.10)))
                    }
                }
            }
            .padding(.horizontal, 18)
        }
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 22)
                .fill(Color.black.opacity(0.66))
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.09), lineWidth: 1))
        )
        .padding(.horizontal, 16)
    }

    private func applyExposure() {
        if let input = viewModel.session.inputs.first as? AVCaptureDeviceInput {
            viewModel.applyManualSettings(to: input.device)
        }
    }

    private var bottomBar: some View {
        HStack(alignment: .center, spacing: 0) {
            Button { if viewModel.capturedImage != nil { viewModel.showEditor = true } } label: {
                Group {
                    if let img = viewModel.capturedImage {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        ZStack {
                            Rectangle().fill(Color(white: 0.14))
                            Image(systemName: "photo.on.rectangle.angled")
                                .foregroundColor(.white.opacity(0.35))
                        }
                    }
                }
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.4), lineWidth: 1))
            }
            .frame(maxWidth: .infinity)

            Button { viewModel.capturePhoto() } label: {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 76, height: 76)
                    Circle().fill(Color.white).frame(width: 62, height: 62)
                }
            }
            .frame(maxWidth: .infinity)

            Button {
                if viewModel.trackingStatus == .idle { viewModel.requestAutoFrame() } else { viewModel.clearTracking() }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            } label: {
                Image(systemName: viewModel.trackingStatus == .idle ? "viewfinder" : "xmark")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(viewModel.trackingStatus == .idle ? .white : .black)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(viewModel.trackingStatus == .idle ? Color.black.opacity(0.45) : Color(hex: "#FFD60A")))
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 8)
    }
}

struct ManualControl: View {
    let label: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    var step: Double = 1.0
    var display: ((Double) -> String)? = nil

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text(label).font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundColor(.white.opacity(0.55))
                Text(display?(value.wrappedValue) ?? (value.wrappedValue.rounded() == value.wrappedValue ? "\(Int(value.wrappedValue))" : String(format: "%.1f", value.wrappedValue)))
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(Color(hex: "#FFD60A"))
            }
            Slider(value: value, in: range, step: step)
                .tint(Color(hex: "#FFD60A"))
                .frame(width: 132)
        }
    }
}
