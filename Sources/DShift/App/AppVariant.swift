import Foundation

/// Which installed copy this is. `scripts/bundle.sh` gives the dev app its own bundle identifier, and everything
/// persistent hangs off that, so a dev build never touches the release app's memory, history, or API keys.
struct AppVariant: Equatable {
    static let releaseIdentifier = "com.kylejeong2.dshift"
    static let current = AppVariant(bundleIdentifier: Bundle.main.bundleIdentifier)

    let isBundled: Bool
    let isDev: Bool

    /// `swift run` has no bundle identifier and shares the release app's data, as it always has.
    init(bundleIdentifier: String?) {
        isBundled = bundleIdentifier == Self.releaseIdentifier || bundleIdentifier == Self.releaseIdentifier + ".dev"
        isDev = bundleIdentifier == Self.releaseIdentifier + ".dev"
    }

    var displayName: String { isDev ? "D-Shift Dev" : "D-Shift" }
    var dataFolderName: String { isDev ? "DShift Dev" : "DShift" }
    var keychainService: String { isDev ? Self.releaseIdentifier + ".dev" : Self.releaseIdentifier }
}
