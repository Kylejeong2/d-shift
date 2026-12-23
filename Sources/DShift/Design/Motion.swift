import SwiftUI

/// Beautiful UI's signature ease, cubic-bezier(0.23, 1, 0.32, 1).
extension Animation {
    static let fadeUp = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.38)
    static let glide = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.22)
}

extension AnyTransition {
    static let fadeUp = AnyTransition.opacity.combined(with: .offset(y: 8))
}
