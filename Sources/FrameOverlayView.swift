import SwiftUI

struct FrameOverlayView: View {
    @EnvironmentObject var viewModel: CameraViewModel

    // Editing state in SwiftUI-normalized space (top-left origin, 0...1).
    @State private var editRect: CGRect?
    @State private var gestureStart: CGRect?

    private let minSize: CGFloat = 0.12
    private let yellow = Color(hex: "#FFD60A")

    enum Corner: CaseIterable, Hashable {
        case topLeft, topRight, bottomLeft, bottomRight
        func point(in rect: CGRect) -> CGPoint {
            switch self {
            case .topLeft:     return CGPoint(x: rect.minX, y: rect.minY)
            case .topRight:    return CGPoint(x: rect.maxX, y: rect.minY)
            case .bottomLeft:  return CGPoint(x: rect.minX, y: rect.maxY)
            case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                if let vision = viewModel.trackedFrame {
                    let swiftRect = editRect ?? swiftNormalized(fromVision: vision)
                    let pixel = CGRect(x: swiftRect.minX * size.width,
                                       y: swiftRect.minY * size.height,
                                       width: swiftRect.width * size.width,
                                       height: swiftRect.height * size.height)
                    let aligned = viewModel.trackingStatus == .aligned && editRect == nil
                    let strokeColor = aligned ? Color.green : yellow

                    // Tracked bounding box — green glow when perfectly aligned.
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(strokeColor, lineWidth: 2)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.08)))
                        .frame(width: pixel.width, height: pixel.height)
                        .position(x: pixel.midX, y: pixel.midY)
                        .shadow(color: aligned ? Color.green.opacity(0.9) : Color.clear, radius: aligned ? 12 : 0)
                        .gesture(moveGesture(size: size))

                    // Corner drag handles — resize, then re-lock on release.
                    ForEach(Corner.allCases, id: \.self) { corner in
                        Circle()
                            .fill(strokeColor)
                            .frame(width: 16, height: 16)
                            .overlay(Circle().stroke(Color.black.opacity(0.4), lineWidth: 1))
                            .contentShape(Circle().inset(by: -12))
                            .position(corner.point(in: pixel))
                            .gesture(resizeGesture(corner: corner, size: size))
                    }
                }

                // Floating prompt / guidance pill
                VStack {
                    if editRect != nil {
                        pill(text: "Size the frame. It locks when you let go.", symbol: nil, highlight: false)
                    } else if let cue = viewModel.guidance, viewModel.trackedFrame != nil {
                        pill(text: cue.text, symbol: cue.symbol, highlight: cue == .perfect)
                    }
                    Spacer()
                }
                .padding(.top, 110)
            }
            .onAppear { viewModel.viewSize = size }
            .onChange(of: size) { _, newSize in viewModel.viewSize = newSize }
            .animation(.interactiveSpring(response: 0.2, dampingFraction: 0.9), value: viewModel.trackedFrame)
        }
    }

    // MARK: - Pill
    private func pill(text: String, symbol: String?, highlight: Bool) -> some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.caption.bold())
            }
            Text(text).font(.caption.bold().monospaced())
        }
        .foregroundColor(highlight ? .black : .white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(highlight ? Color.green : Color.black.opacity(0.55)))
        .overlay(Capsule().stroke(highlight ? Color.green : yellow.opacity(0.6), lineWidth: 1))
        .shadow(color: highlight ? Color.green.opacity(0.8) : Color.clear, radius: 10)
    }

    // MARK: - Coordinate flips (the flip is its own inverse)
    private func swiftNormalized(fromVision r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: 1 - r.minY - r.height, width: r.width, height: r.height)
    }
    private func visionNormalized(fromSwift r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: 1 - r.minY - r.height, width: r.width, height: r.height)
    }

    private func currentSwiftRect() -> CGRect {
        editRect ?? swiftNormalized(fromVision: viewModel.trackedFrame ?? .zero)
    }

    private func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
        min(max(v, lo), hi)
    }

    // MARK: - Gestures
    private func moveGesture(size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                let start = gestureStart ?? currentSwiftRect()
                if gestureStart == nil { gestureStart = start }
                var r = start
                r.origin.x = clamp(start.minX + value.translation.width / size.width, 0, 1 - start.width)
                r.origin.y = clamp(start.minY + value.translation.height / size.height, 0, 1 - start.height)
                editRect = r
            }
            .onEnded { _ in commit() }
    }

    private func resizeGesture(corner: Corner, size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                let start = gestureStart ?? currentSwiftRect()
                if gestureStart == nil { gestureStart = start }
                let dx = value.translation.width / size.width
                let dy = value.translation.height / size.height
                var minX = start.minX, minY = start.minY, maxX = start.maxX, maxY = start.maxY
                switch corner {
                case .topLeft:     minX += dx; minY += dy
                case .topRight:    maxX += dx; minY += dy
                case .bottomLeft:  minX += dx; maxY += dy
                case .bottomRight: maxX += dx; maxY += dy
                }
                minX = clamp(minX, 0, maxX - minSize)
                minY = clamp(minY, 0, maxY - minSize)
                maxX = clamp(maxX, minX + minSize, 1)
                maxY = clamp(maxY, minY + minSize, 1)
                editRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            }
            .onEnded { _ in commit() }
    }

    /// "It locks when you let go" — hand the edited rect back to Vision as a new target.
    private func commit() {
        if let r = editRect {
            viewModel.updateTrackingFrame(manuallyNormalizedRect: visionNormalized(fromSwift: r))
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        }
        editRect = nil
        gestureStart = nil
    }
}

// MARK: - Kodak yellow accent (shared module-wide; do not redeclare elsewhere)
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
