import AppKit
import Foundation
import Testing
import WebKit

@testable import DShift

struct IsolatedWebViewTests {
    @Test @MainActor func networkFeaturesOutsideTheContentPolicyAreOff() async throws {
        let webView = WKWebView(frame: .zero, configuration: .isolated())
        let peerConnection = try await webView.evaluateJavaScript("typeof RTCPeerConnection") as? String
        #expect(peerConnection == "undefined")

        let preferences = webView.configuration.preferences
        let isEnabled = NSSelectorFromString("_isEnabledForFeature:")
        typealias Getter = @convention(c) (NSObject, Selector, NSObject) -> Bool
        let getter = unsafeBitCast(preferences.method(for: isEnabled), to: Getter.self)
        let list = try #require(WKPreferences.perform(NSSelectorFromString("_features")))
        let features = try #require(list.takeUnretainedValue() as? [NSObject])
        let preconnect = try #require(features.first { $0.value(forKey: "key") as? String == "LinkPreconnect" })
        #expect(!getter(preferences, isEnabled, preconnect))
    }
}
