import SwiftUI

struct FrameOverlayView: View {
    @EnvironmentObject var viewModel: CameraViewModel
    @State private var editRect: CGRect?
    @State private var gestureStart: CGRect?
    private let minSize: CGFloat = 0.10
    private let yellow = Color(hex: "#FFD60A")

    enum Corner: CaseIterable, Hashable {
        case topLeft, topRight, bottomLeft, bottomRight
        func point(in r: CGRect) -> CGPoint {
            switch self {
            case .topLeft: return CGPoint(x: r.minX, y: r.minY)
            case .topRight: return CGPoint(x: r.maxX, y: r.minY)
            case .bottomLeft: return CGPoint(x: r.minX, y: r.maxY)
            case .bottomRight: return CGPoint(x: r.maxX, y: r.maxY)
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                if let vision = viewModel.trackedFrame {
                    let sr = editRect ?? swiftNorm(vision)
                    let px = CGRect(x: sr.minX * size.width, y: sr.minY * size.height,
                                    width: sr.width * size.width, height: sr.height * size.height)
                    let aligned = viewModel.trackingStatus == .aligned && editRect == nil
                    let stroke = aligned ? Color.green : yellow

                    RoundedRectangle(cornerRadius: 10)
                        .stroke(stroke, lineWidth: 1.75)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.05)))
                        .frame(width: px.width, height: px.height)
                        .position(x: px.midX, y: px.midY)
                        .shadow(color: aligned ? Color.green.opacity(0.9) : .clear, radius: aligned ? 14 : 0)
                        .gesture(moveGesture(size))

                    ForEach(Corner.allCases, id: \.self) { c in
                        Circle().fill(stroke)
                            .frame(width: 12, height: 12)
                            .overlay(Circle().stroke(Color.black.opacity(0.45), lineWidth: 1))
                            .contentShape(Circle().inset(by: -14))
                            .position(c.point(in: px))
                            .gesture(resizeGesture(c, size))
                    }
                }
                VStack(spacing: 8) {
                    if editRect != nil {
                        pill("Size the frame. It locks when you let go.", nil, false)
                    } else if let cue = viewModel.guidance, viewModel.trackedFrame != nil {
                        pill(cue.text, cue.symbol, cue == .perfect)
                        sizeControl
                    }
                    Spacer()
                }
                .padding(.top, 104)
            }
            .onAppear { viewModel.viewSize = size }
            .onChange(of: size) { _, s in viewModel.viewSize = s }
            .animation(.interactiveSpring(response: 0.18, dampingFraction: 0.9), value: viewModel.trackedFrame)
        }
        .ignoresSafeArea()   // matches the full-bleed preview coordinate space
    }

    // Always-visible live sizing: shrink / grow the locked frame and re-lock.
    private var sizeControl: some View {
        HStack(spacing: 12) {
            Button {
                viewModel.adjustFrameSize(0.85)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(yellow)
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
            }
            Text(spanText)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.85))
                .frame(minWidth: 42)
            Button {
                viewModel.adjustFrameSize(1.18)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(yellow)
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .background(Capsule().fill(Color.black.opacity(0.6)))
        .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
    }

    private var spanText: String {
        guard let r = viewModel.trackedFrame else { return "—" }
        return "\(Int((max(r.width, r.height) * 100).rounded()))%"
    }

    private func pill(_ text: String, _ symbol: String?, _ highlight: Bool) -> some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .bold)) }
            Text(text).font(.system(size: 12, weight: .bold, design: .monospaced))
        }
        .foregroundColor(highlight ? .black : .white)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Capsule().fill(highlight ? Color.green : Color.black.opacity(0.6)))
        .overlay(Capsule().stroke(highlight ? Color.green : yellow.opacity(0.6), lineWidth: 1))
        .shadow(color: highlight ? Color.green.opacity(0.8) : .clear, radius: 10)
    }

    private func swiftNorm(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: 1 - r.minY - r.height, width: r.width, height: r.height) }
    private func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { min(max(v, lo), hi) }
    private func current() -> CGRect { editRect ?? swiftNorm(viewModel.trackedFrame ?? .zero) }

    private func moveGesture(_ size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { v in
                let s = gestureStart ?? current()
                if gestureStart == nil { gestureStart = s }
                var r = s
                r.origin.x = clamp(s.minX + v.translation.width / size.width, 0, 1 - s.width)
                r.origin.y = clamp(s.minY + v.translation.height / size.height, 0, 1 - s.height)
                editRect = r
            }
            .onEnded { _ in commit() }
    }

    private func resizeGesture(_ corner: Corner, _ size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { v in
                let s = gestureStart ?? current()
                if gestureStart == nil { gestureStart = s }
                let dx = v.translation.width / size.width, dy = v.translation.height / size.height
                var minX = s.minX, minY = s.minY, maxX = s.maxX, maxY = s.maxY
                switch corner {
                case .topLeft: minX += dx; minY += dy
                case .topRight: maxX += dx; minY += dy
                case .bottomLeft: minX += dx; maxY += dy
                case .bottomRight: maxX += dx; maxY += dy
                }
                minX = clamp(minX, 0, maxX - minSize); minY = clamp(minY, 0, maxY - minSize)
                maxX = clamp(maxX, minX + minSize, 1); maxY = clamp(maxY, minY + minSize, 1)
                editRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            }
            .onEnded { _ in commit() }
    }

    private func commit() {
        if let r = editRect {
            viewModel.updateTrackingFrame(manuallyNormalizedRect: swiftNorm(r))
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        }
        editRect = nil; gestureStart = nil
    }
}

extension Color {
    init(hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: h).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch h.count {
        case 6: (a, r, g, b) = (255, (int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default: (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: Double(a) / 255)
    }
}
