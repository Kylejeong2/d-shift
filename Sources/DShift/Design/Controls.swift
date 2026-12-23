import SwiftUI

struct IconButton: View {
    let systemName: String
    let help: String
    var size: CGFloat = 22
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .scaledFont(size / 2, weight: .semibold)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
    }
}

struct HoverFillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverFill(configuration: configuration)
    }

    private struct HoverFill: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .background(
                    Theme.innerShape.fill(
                        configuration.isPressed ? Theme.pressedFill : isHovered ? Theme.hoverFill : .clear)
                )
                .onHover { isHovered = $0 }
                .animation(.easeOut(duration: 0.1), value: isHovered)
        }
    }
}

/// A labeled button for a decision. The primary one carries the accent color.
struct ActionButtonStyle: ButtonStyle {
    var isPrimary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaledFont(13, weight: .medium)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .background(isPrimary ? Color.accentColor : .white.opacity(0.14), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// A small filled circle around one symbol.
struct RoundButtonStyle: ButtonStyle {
    static let quietTint = Color.white.opacity(0.16)

    var tint = quietTint

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaledFont(12, weight: .bold)
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(tint, in: Circle())
            .contentShape(Circle())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
