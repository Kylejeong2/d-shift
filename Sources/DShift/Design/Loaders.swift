import SwiftUI

/// The pixel-grid loader on its own clock, for places that don't already run a TimelineView.
struct LivePixelGrid: View {
    var body: some View {
        TimelineView(.animation) { PixelGrid(time: $0.date.timeIntervalSinceReferenceDate) }
    }
}

struct LiveShimmerText: View {
    let text: String

    var body: some View {
        TimelineView(.animation) { ShimmerText(text: text, time: $0.date.timeIntervalSinceReferenceDate) }
    }
}

struct PixelGrid: View {
    private static let period = 0.65
    /// Per-pixel delays in seconds, row by row, matching the reference's diagonal sweep.
    private static let delays = [0.09, 0.18, 0.27, 0, 0.09, 0.18, 0.09, 0.18, 0.27]
    private static let restingOpacity = 0.15

    let time: TimeInterval

    var body: some View {
        Grid(horizontalSpacing: 1.5, verticalSpacing: 1.5) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { column in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(.primary)
                            .frame(width: 4, height: 4)
                            .opacity(opacity(delay: Self.delays[row * 3 + column]))
                    }
                }
            }
        }
    }

    private func opacity(delay: Double) -> Double {
        let phase = ((time - delay) / Self.period).truncatingRemainder(dividingBy: 1)
        let pulse = (1 - cos(phase * 2 * .pi)) / 2
        return Self.restingOpacity + (1 - Self.restingOpacity) * pulse
    }
}

struct ShimmerText: View {
    private static let period = 1.4

    let text: String
    let time: TimeInterval

    var body: some View {
        let phase = (time / Self.period).truncatingRemainder(dividingBy: 1)
        Text(text)
            .scaledFont(13, weight: .medium)
            .foregroundStyle(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.4), location: 0.35),
                        .init(color: .white, location: 0.5),
                        .init(color: .white.opacity(0.4), location: 0.65),
                    ],
                    startPoint: UnitPoint(x: 1.5 - phase * 2, y: 0.5),
                    endPoint: UnitPoint(x: 2.5 - phase * 2, y: 0.5)
                )
            )
    }
}
