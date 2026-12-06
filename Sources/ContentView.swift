import SwiftUI
import AVFoundation

struct ContentView: View {
    @EnvironmentObject var viewModel: CameraViewModel
    
    var body: some View {
        ZStack {
            // 1. Camera Preview
            CameraPreviewView()
                .ignoresSafeArea()
                .onAppear { viewModel.startSession() }
                .onDisappear { viewModel.stopSession() }
            
            // 2. Aspect Ratio Mask (Visual Only)
            GeometryReader { geo in
                let targetHeight = geo.size.width / viewModel.aspectRatio.value
                let yOffset = (geo.size.height - targetHeight) / 2
                
                VStack {
                    Color.black.opacity(0.8).frame(height: max(0, yOffset))
                    Spacer().frame(height: targetHeight)
                    Color.black.opacity(0.8).frame(height: max(0, geo.size.height - targetHeight - yOffset))
                }
            }
            .allowsHitTesting(false)
            
            // 3. Overlays
            PoseOverlayView()
            FrameOverlayView()
            
            // 4. UI Controls
            VStack {
                // Top Bar
                HStack {
                    Button(action: { viewModel.showManualControls.toggle() }) {
                        Image(systemName: viewModel.showManualControls ? "slider.horizontal.3" : "slider.horizontal.3")
                            .font(.title2)
                            .foregroundColor(.white)
                            .padding(10)
                            .background(Color.black.opacity(0.4))
                            .clipShape(Circle())
                    }
                    
                    Spacer()
                    
                    // Zoom Pills
                    HStack(spacing: 8) {
                        ForEach([1.0, 2.0, 3.0], id: \.self) { zoom in
                            Button(action: {
                                if let device = viewModel.session.inputs.first as? AVCaptureDeviceInput {
                                    viewModel.setZoom(zoom, device: device.device)
                                }
                            }) {
                                Text("\(Int(zoom))x")
                                    .font(.caption.bold().monospaced())
                                    .foregroundColor(viewModel.zoomFactor == zoom ? .black : .white)
                                    .frame(width: 36, height: 36)
                                    .background(viewModel.zoomFactor == zoom ? Color(hex: "#FFD60A") : Color.black.opacity(0.4))
                                    .clipShape(Circle())
                            }
                        }
                    }
                    
                    Spacer()
                    
                    // Aspect Ratio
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
                
                // Manual Controls Strip (Collapsible)
                if viewModel.showManualControls {
                    HStack(spacing: 20) {
                        ManualControl(label: "ISO", value: Binding(
                            // FIXED: Explicitly cast to Double
                            get: { Double(viewModel.iso) },
                            set: { 
                                viewModel.iso = Float($0)
                                if let device = viewModel.session.inputs.first as? AVCaptureDeviceInput {
                                    viewModel.applyManualSettings(to: device.device)
                                }
                            }
                        ), range: 50...3200)
                        
                        ManualControl(label: "EV", value: Binding(
                            get: { viewModel.exposureBias },
                            set: { 
                                viewModel.exposureBias = $0
                                if let device = viewModel.session.inputs.first as? AVCaptureDeviceInput {
                                    viewModel.applyManualSettings(to: device.device)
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
                    // Recent Photo Thumbnail
                    Button(action: { if viewModel.capturedImage != nil { viewModel.showEditor = true } }) {
                        Group {
                            if let img = viewModel.capturedImage {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Rectangle().fill(Color.darkGray)
                            }
                        }
                        .frame(width: 50, height: 50)
                        .cornerRadius(8)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.5), lineWidth: 1))
                    }
                    
                    // Shutter Button
                    Button(action: { viewModel.capturePhoto() }) {
                        Circle()
                            .stroke(Color.white, lineWidth: 4)
                            .frame(width: 70, height: 70)
                            .overlay(Circle().fill(Color.white).padding(6))
                    }
                    
                    // Auto Frame Button
                    Button(action: {
                        viewModel.trackingStatus = .searching
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }) {
                        Image(systemName: "viewfinder")
                            .font(.title2)
                            .foregroundColor(viewModel.trackingStatus == .idle ? .white : Color(hex: "#FFD60A"))
                            .frame(width: 50, height: 50)
                            .background(Color.black.opacity(0.4))
                            .clipShape(Circle())
                    }
                }
                .padding(.bottom, 40)
            }
            
            // 5. Film Editor Sheet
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
            // FIXED: Compare Double to Double to satisfy strict Swift typing
            Text(value.wrappedValue == Double(Int(value.wrappedValue)) ? "\(Int(value.wrappedValue))" : String(format: "%.1f", value.wrappedValue))
                .font(.headline.monospaced())
                .foregroundColor(Color(hex: "#FFD60A"))
            Slider(value: value, in: range, step: step)
                .frame(width: 100)
        }
    }
}
