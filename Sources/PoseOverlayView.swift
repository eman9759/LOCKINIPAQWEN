import SwiftUI

struct PoseOverlayView: View {
    @EnvironmentObject var viewModel: CameraViewModel
    @State private var showPoseGuide = false
    @State private var showGrid = true

    var body: some View {
        ZStack {
            // Grid spans the FULL preview (safe-area ignored) so lines match the feed.
            if showGrid {
                GeometryReader { geo in
                    Path { p in
                        for i in 1...2 {
                            let x = geo.size.width * CGFloat(i) / 3
                            let y = geo.size.height * CGFloat(i) / 3
                            p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: geo.size.height))
                            p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: geo.size.width, y: y))
                        }
                    }
                    .stroke(Color.white.opacity(0.22), lineWidth: 0.7)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }

            if showPoseGuide {
                Image(systemName: "figure.stand")
                    .resizable().scaledToFit()
                    .frame(height: 340)
                    .foregroundColor(.white.opacity(0.30))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color(hex: "#FFD60A").opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                            .frame(width: 210, height: 360)
                    )
                    .allowsHitTesting(false)
            }

            VStack {
                HStack {
                    Spacer()
                    ZStack {
                        Capsule().fill(Color.black.opacity(0.5)).frame(width: 110, height: 8)
                        Capsule().stroke(Color.white.opacity(0.25), lineWidth: 0.7).frame(width: 110, height: 8)
                        Circle()
                            .fill(abs(viewModel.pitchAngle) < 2 ? Color.green : Color(hex: "#FFD60A"))
                            .frame(width: 12, height: 12)
                            .offset(x: CGFloat(max(-5, min(5, viewModel.pitchAngle))) * 9)
                            .animation(.spring(response: 0.25), value: viewModel.pitchAngle)
                    }
                    .padding(.trailing, 18).padding(.top, 4)
                }
                Spacer()
                HStack(spacing: 10) {
                    Button { showGrid.toggle() } label: {
                        Image(systemName: "grid")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(showGrid ? .black : .white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(showGrid ? Color(hex: "#FFD60A") : Color.black.opacity(0.45)))
                    }
                    Button { showPoseGuide.toggle() } label: {
                        Image(systemName: "figure.stand")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(showPoseGuide ? .black : .white)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(showPoseGuide ? Color(hex: "#FFD60A") : Color.black.opacity(0.45)))
                    }
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 210)
            }
        }
    }
}
