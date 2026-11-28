import SwiftUI

/// A soft highlight that sweeps across the view while content loads.
/// Static under Reduce Motion.
struct Shimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .overlay {
                if !reduceMotion {
                    GeometryReader { geometry in
                        let width = geometry.size.width
                        LinearGradient(colors: [.clear, .white.opacity(0.28), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: max(width * 0.45, 40))
                            .offset(x: -width * 0.45 + phase * width * 1.45)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.25).delay(0.1).repeatForever(autoreverses: false)) { phase = 1 }
            }
    }
}

extension View {
    func shimmer() -> some View { modifier(Shimmer()) }
}

/// A rounded placeholder bar.
struct SkeletonBar: View {
    var width: CGFloat?
    var height: CGFloat
    var cornerRadius: CGFloat = 6

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(.quaternary)
            .frame(width: width, height: height)
            .shimmer()
            .accessibilityHidden(true)
    }
}

/// Faint candle silhouettes standing in for a chart that is loading.
struct SkeletonChart: View {
    var height: CGFloat
    var label: String?

    var body: some View {
        Canvas { context, size in
            let count = max(Int(size.width / 9), 8)
            let step = size.width / CGFloat(count)
            // Deterministic gentle random walk so the shape doesn't jump on redraw.
            var level = 0.5
            for i in 0..<count {
                let wobble = sin(Double(i) * 0.9) * 0.08 + sin(Double(i) * 0.31) * 0.12
                level = min(max(0.5 + wobble + Double(i % 7 == 0 ? 0.06 : -0.01), 0.15), 0.85)
                let body = 0.08 + abs(sin(Double(i) * 1.7)) * 0.14
                let wick = body + 0.06
                let center = size.height * (1 - level)
                let x = CGFloat(i) * step + step * 0.2
                let w = step * 0.6
                context.fill(Path(CGRect(x: x + w / 2 - 0.5, y: center - size.height * wick / 2, width: 1, height: size.height * wick)),
                             with: .style(.quaternary))
                context.fill(Path(roundedRect: CGRect(x: x, y: center - size.height * body / 2, width: w, height: size.height * body),
                                  cornerRadius: 1.5), with: .style(.quaternary))
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .shimmer()
        .overlay(alignment: .bottomLeading) {
            if let label {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(6)
            }
        }
        .accessibilityLabel(label ?? "Loading")
    }
}
