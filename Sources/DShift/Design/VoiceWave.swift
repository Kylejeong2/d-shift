import SwiftUI

/// Five bars that follow a voice. `level` runs from 0 to 1. While `isTalking` is true the bars move on their own, for
/// speech that has no measured level.
struct VoiceWave: View {
    private static let weights = [0.55, 0.85, 1, 0.8, 0.5]
    private static let restingHeight: CGFloat = 5
    private static let height: CGFloat = 28

    var level: Double
    var isTalking = false
    var color: Color = .white

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if isTalking, !reduceMotion {
            TimelineView(.animation) { timeline in
                bars { index in
                    let time = timeline.date.timeIntervalSinceReferenceDate
                    return 0.35 + 0.3 * (1 + sin(time * 9 + Double(index) * 1.1))
                }
            }
        } else {
            bars { _ in reduceMotion && isTalking ? 0.5 : min(max(level, 0), 1) }
                .animation(.easeOut(duration: 0.1), value: level)
        }
    }

    private func bars(_ amount: @escaping (Int) -> Double) -> some View {
        HStack(spacing: 3) {
            ForEach(Self.weights.indices, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(
                        width: 4,
                        height: Self.restingHeight
                            + (Self.height - Self.restingHeight) * Self.weights[index] * amount(index))
            }
        }
        .frame(height: Self.height)
        .accessibilityHidden(true)
    }
}
