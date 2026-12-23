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
            .scaledFont(14, weight: .semibold)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: 34)
            .background(isPrimary ? Color.accentColor : .white.opacity(0.16), in: Theme.innerShape)
            .contentShape(Theme.innerShape)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.glide, value: configuration.isPressed)
    }
}
