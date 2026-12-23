import SwiftUI

/// Surfaces, colors, and type shared by the sidebar and Pilot.
enum Theme {
    static let surfaceShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    static let innerShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    static let surfaceFill = Color.black.opacity(0.4)
    static let stroke = Color.white.opacity(0.1)
    /// Text that has to stay readable over any desktop. System secondary text is too faint for that.
    static let quietText = Color.white.opacity(0.72)
    static let hoverFill = Color.white.opacity(0.07)
    static let pressedFill = Color.white.opacity(0.12)
}

private struct ScaledFont: ViewModifier {
    @AppStorage(TextZoom.storageKey) private var zoom = 1.0
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design

    func body(content: Content) -> some View {
        content.font(.system(size: size * zoom, weight: weight, design: design))
    }
}

extension View {
    /// A system font that follows the sidebar's text zoom.
    func scaledFont(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(ScaledFont(size: size, weight: weight, design: design))
    }
}
