import SwiftUI

struct PoseOverlayView: View {
    @EnvironmentObject var viewModel: CameraViewModel
    @State private var showPoseGuide = false
    
    var body: some View {
        VStack {
            // Spirit Level
            HStack {
                Spacer()
                ZStack {
                    Capsule()
                        .fill(Color.black.opacity(0.5))
                        .frame(width: 120, height: 8)
                    
                    // Bubble moves opposite to pitch to stay "level"
                    Circle()
                        .fill(viewModel.pitchAngle < 2 && viewModel.pitchAngle > -2 ? Color.green : Color(hex: "#FFD60A"))
                        .frame(width: 12, height: 12)
                        .offset(x: CGFloat(viewModel.pitchAngle) * 10)
                        .animation(.spring(response: 0.3), value: viewModel.pitchAngle)
                }
                .padding(.top, 60)
                .padding(.trailing, 20)
            }
            
            Spacer()
            
            // Pose Guide Toggle
            HStack {
                Button(action: { 
                    withAnimation { showPoseGuide.toggle() }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }) {
                    Image(systemName: showPoseGuide ? "figure.stand" : "figure.stand.circle")
                        .font(.title2)
                        .foregroundColor(.white)
                        .padding(12)
                        .background(Color.black.opacity(0.5))
                        .clipShape(Circle())
                }
                Spacer()
            }
            .padding(.bottom, 120)
            .padding(.horizontal, 20)
            
            // Rule of Thirds Grid (always visible or toggleable)
            GeometryReader { geo in
                Path { path in
                    // Vertical lines
                    path.move(to: CGPoint(x: geo.size.width / 3, y: 0))
                    path.addLine(to: CGPoint(x: geo.size.width / 3, y: geo.size.height))
                    path.move(to: CGPoint(x: geo.size.width * 2 / 3, y: 0))
                    path.addLine(to: CGPoint(x: geo.size.width * 2 / 3, y: geo.size.height))
                    // Horizontal lines
                    path.move(to: CGPoint(x: 0, y: geo.size.height / 3))
                    path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height / 3))
                    path.move(to: CGPoint(x: 0, y: geo.size.height * 2 / 3))
                    path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height * 2 / 3))
                }
                .stroke(Color.white.opacity(0.3), lineWidth: 1)
            }
            .allowsHitTesting(false)
        }
        .overlay(
            Group {
                if showPoseGuide {
                    Image(systemName: "figure.stand")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 200, height: 400)
                        .foregroundColor(.white.opacity(0.4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color(hex: "#FFD60A"), lineWidth: 2)
                                .frame(width: 220, height: 420)
                        )
                }
            }
        )
    }
}
