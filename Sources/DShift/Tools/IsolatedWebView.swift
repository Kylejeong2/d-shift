import WebKit

extension WKWebViewConfiguration {
    /// WebKit features that reach the network without being covered by a content security policy. Each looks up or
    /// connects to any host name a page gives it, which is enough to carry text out.
    static let uncoveredFeatures: Set<String> = [
        "PeerConnectionEnabled", "WebTransportEnabled", "LinkPreconnect", "LinkPreconnectEarlyHintsEnabled",
        "LinkPrefetchEnabled", "SpeculationRulesPrefetchEnabled",
    ]

    /// For pages that run code or markup the model wrote. The switches are private WebKit API, so each is checked for
    /// before use; `IsolatedWebViewTests` fails if a macOS update stops them working.
    static func isolated() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let preferences = configuration.preferences
        let list = NSSelectorFromString("_features")
        let setEnabled = NSSelectorFromString("_setEnabled:forFeature:")
        guard WKPreferences.responds(to: list), preferences.responds(to: setEnabled),
            let features = WKPreferences.perform(list)?.takeUnretainedValue() as? [NSObject]
        else { return configuration }
        typealias Setter = @convention(c) (NSObject, Selector, Bool, NSObject) -> Void
        let setter = unsafeBitCast(preferences.method(for: setEnabled), to: Setter.self)
        for feature in features where uncoveredFeatures.contains(feature.value(forKey: "key") as? String ?? "") {
            setter(preferences, setEnabled, false, feature)
        }
        return configuration
    }
}
