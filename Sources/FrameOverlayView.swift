import SwiftUI

struct FrameOverlayView: View {
    @EnvironmentObject var viewModel: CameraViewModel
    
    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let frame = viewModel.trackedFrame {
                    // Direct conversion from Vision normalized (bottom-left origin) to SwiftUI (top-left origin)
                    let x = frame.origin.x * geo.size.width
                    let y = (1.0 - frame.origin.y - frame.height) * geo.size.height
                    let w = frame.width * geo.size.width
                    let h = frame.height * geo.size.height
                    
                    let actualRect = CGRect(x: x, y: y, width: w, height: h)
                    
                    ZStack {
                        // Bounding Box
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color(hex: "#FFD60A"), lineWidth: 2)
                            .background(Color.black.opacity(0.1))
                        
                        // Corner Handles
                        CornerHandle(position: .topLeft)
                        CornerHandle(position: .topRight)
                        CornerHandle(position: .bottomLeft)
                        CornerHandle(position: .bottomRight)
                        
                        // Alignment Cue
                        if viewModel.trackingStatus == .aligned {
                            Text("Perfect")
                                .font(.caption.bold().monospaced())
                                .foregroundColor(.green)
                                .padding(6)
                                .background(Color.black.opacity(0.6))
                                .cornerRadius(8)
                                .offset(y: -actualRect.height/2 - 20)
                        }
                    }
                    .frame(width: actualRect.width, height: actualRect.height)
                    .position(x: actualRect.midX, y: actualRect.midY)
                    .gesture(
                        DragGesture()
                            .onChanged { _ in }
                            .onEnded { _ in
                                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                            }
                    )
                }
                
                // Floating Prompt
                if viewModel.trackingStatus == .locked {
                    Text("Size the frame. It locks when you let go.")
                        .font(.caption.monospaced())
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.6).clipShape(Capsule()))
                        .position(x: geo.size.width / 2, y: 100)
                }
            }
        }
    }
}

struct CornerHandle: View {
    enum Position { case topLeft, topRight, bottomLeft, bottomRight }
    let position: Position
    
    var body: some View {
        let isLeft = position == .topLeft || position == .bottomLeft
        let isTop = position == .topLeft || position == .topRight
        
        Rectangle()
            .fill(Color(hex: "#FFD60A"))
            .frame(width: 12, height: 12)
            .position(x: isLeft ? 6 : -6, y: isTop ? 6 : -6)
    }
}

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 6: (a, r, g, b) = (255, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default: (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: Double(a) / 255)
    }
}
