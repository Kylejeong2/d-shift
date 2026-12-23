import SwiftUI

/// Beautiful UI's signature ease, cubic-bezier(0.23, 1, 0.32, 1).
extension Animation {
    static let fadeUp = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.38)
    static let glide = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.22)
}

extension AnyTransition {
    static let fadeUp = AnyTransition.opacity.combined(with: .offset(y: 8))
}

/// Swaps one state for the next in place, or cross-fades when the user asked for less motion.
private struct StateSwap: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion { content.transition(.opacity) } else { content.transition(.blurReplace) }
    }
}

extension View {
    func swapsInPlace() -> some View { modifier(StateSwap()) }
}
