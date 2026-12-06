import SwiftUI
import AVFoundation

struct ContentView: View {
    @EnvironmentObject var viewModel: CameraViewModel

    var body: some View {
        ZStack {
            CameraPreviewView()
                .ignoresSafeArea()
                .onAppear { viewModel.startSession() }
                .onDisappear { viewModel.stopSession() }

            // Aspect Ratio Mask
            GeometryReader { geo in
                let targetHeight = geo.size.width / viewModel.aspectRatio.value
                let yOffset = max(0, (geo.size.height - targetHeight) / 2)
                VStack(spacing: 0) {
                    Color.black.opacity(0.8).frame(height: yOffset)
                    Color.clear.frame(height: min(targetHeight, geo.size.height))
                    Color.black.opacity(0.8).frame(maxHeight: .infinity)
                }
            }
            .allowsHitTesting(false)

            PoseOverlayView()
            FrameOverlayView()

            VStack {
                // Top Bar
                HStack {
                    Button(action: { viewModel.showManualControls.toggle() }) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.title2)
                            .foregroundColor(.white)
                            .padding(10)
                            .background(Color.black.opacity(0.4))
                            .clipShape(Circle())
                    }

                    Spacer()

                    // Adaptive zoom pills: 0.5x appears only if an ultra-wide lens exists.
                    HStack(spacing: 8) {
                        ForEach(viewModel.zoomPresets, id: \.self) { zoom in
                            Button(action: {
                                viewModel.setZoom(zoom)
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }) {
                                Text(zoom == zoom.rounded() ? "\(Int(zoom))x" : String(format: "%.1fx", zoom))
                                    .font(.caption.bold().monospaced())
                                    .foregroundColor(abs(viewModel.zoomFactor - zoom) < 0.05 ? .black : .white)
                                    .frame(width: 40, height: 36)
                                    .background(abs(viewModel.zoomFactor - zoom) < 0.05 ? Color(hex: "#FFD60A") : Color.black.opacity(0.4))
                                    .clipShape(Capsule())
                            }
                        }
                    }

                    Spacer()

                    Menu {
                        ForEach(CameraViewModel.AspectRatioPreset.allCases, id: \.self) { ratio in
                            Button(ratio.rawValue) { viewModel.aspectRatio = ratio }
                        }
                    } label: {
                        Text(viewModel.aspectRatio.rawValue)
                            .font(.caption.bold().monospaced())
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.4))
                            .cornerRadius(16)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 60)

                Spacer()

                // Manual Controls Strip
                if viewModel.showManualControls {
                    HStack(spacing: 20) {
                        ManualControl(label: "ISO", value: Binding(
                            get: { Double(viewModel.iso) },
                            set: { newValue in
                                viewModel.iso = Float(newValue)
                                if let input = viewModel.session.inputs.first as? AVCaptureDeviceInput {
                                    viewModel.applyManualSettings(to: input.device)
                                }
                            }
                        ), range: 50...3200)

                        ManualControl(label: "EV", value: Binding(
                            get: { Double(viewModel.exposureBias) },
                            set: { newValue in
                                viewModel.exposureBias = Float(newValue)
                                if let input = viewModel.session.inputs.first as? AVCaptureDeviceInput {
                                    viewModel.applyManualSettings(to: input.device)
                                }
                            }
                        ), range: -2...2, step: 0.5)
                    }
                    .padding()
                    .background(Color.black.opacity(0.6))
                    .cornerRadius(16)
                    .padding(.horizontal, 20)
                }

                // Bottom Bar
                HStack(alignment: .center, spacing: 40) {
                    Button(action: { if viewModel.capturedImage != nil { viewModel.showEditor = true } }) {
                        Group {
                            if let img = viewModel.capturedImage {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Rectangle().fill(Color(white: 0.15))
                            }
                        }
                        .frame(width: 50, height: 50)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.5), lineWidth: 1))
                    }

                    Button(action: { viewModel.capturePhoto() }) {
                        Circle()
                            .stroke(Color.white, lineWidth: 4)
                            .frame(width: 70, height: 70)
                            .overlay(Circle().fill(Color.white).padding(6))
                    }

                    // Auto Frame: tap to scan; tap again while locked to clear/unlock.
                    Button(action: {
                        if viewModel.trackingStatus == .idle {
                            viewModel.requestAutoFrame()
                        } else {
                            viewModel.clearTracking()
                        }
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }) {
                        Image(systemName: viewModel.trackingStatus == .idle ? "viewfinder" : "xmark.viewfinder")
                            .font(.title2)
                            .foregroundColor(viewModel.trackingStatus == .idle ? .white : Color(hex: "#FFD60A"))
                            .frame(width: 50, height: 50)
                            .background(Color.black.opacity(0.4))
                            .clipShape(Circle())
                    }
                }
                .padding(.bottom, 40)
            }

            if viewModel.showEditor {
                FilmEditorView()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4), value: viewModel.showManualControls)
        .animation(.spring(response: 0.4), value: viewModel.showEditor)
    }
}

struct ManualControl: View {
    let label: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    var step: Double = 1.0

    var body: some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.caption2.monospaced())
                .foregroundColor(.gray)
            Text(value.wrappedValue.rounded() == value.wrappedValue
                 ? "\(Int(value.wrappedValue))"
                 : String(format: "%.1f", value.wrappedValue))
                .font(.headline.monospaced())
                .foregroundColor(Color(hex: "#FFD60A"))
            Slider(value: value, in: range, step: step)
                .frame(width: 100)
        }
    }
}
