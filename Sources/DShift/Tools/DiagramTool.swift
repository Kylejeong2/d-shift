import AppKit
import WebKit

/// Renders a Mermaid diagram to an image shown in the chat. The image also goes back to Claude so it can check
/// the result and fix layout or syntax problems.
struct DiagramTool: Tool {
    let name = "make_diagram"
    let description = """
        Draw a diagram (flowchart, sequence, architecture, state, class, ER, timeline, mindmap) from Mermaid source and \
        show it to the user as an image inside the sidebar. Only use this when the user explicitly asks for a diagram in \
        the chat; for other visual explanations use draw_on_screen, show_3d_model, or scratchpad. The sidebar is narrow: prefer top-to-bottom layouts (`flowchart TD`), short node labels, and at \
        most about 15 nodes. Use subgraphs to show ownership or boundaries. Returns the rendered image, or the Mermaid \
        error so you can fix the source and try again.
        """
    let inputSchema: JSON = [
        "type": "object",
        "properties": [
            "mermaid": ["type": "string", "description": "Mermaid diagram source, without code fences."],
            "title": ["type": "string", "description": "Short caption shown above the diagram."],
        ],
        "required": ["mermaid"],
        "additionalProperties": false,
    ]
    let maxCallsPerTurn: Int? = 4

    func requiresApproval(for input: JSON) -> Bool { false }

    func run(_ input: JSON) async throws -> ToolOutput {
        let source = (input["mermaid"] as? String ?? "")
            .replacingOccurrences(of: "```mermaid", with: "")
            .replacingOccurrences(of: "```", with: "")
        let image = try await DiagramRenderer.shared.render(source)
        let title = input["title"] as? String
        Log.info("diagram", "rendered \(title ?? "untitled") \(image.count) bytes")
        return ToolOutput(text: "Rendered\(title.map { " \"\($0)\"" } ?? ""). The user sees the image.", jpeg: image)
    }
}

/// One offscreen WKWebView running Mermaid. Mermaid loads from jsDelivr on first use and is cached by WebKit.
@MainActor
final class DiagramRenderer: NSObject, WKNavigationDelegate {
    static let shared = DiagramRenderer()

    private static let maxWidth: CGFloat = 1400
    private static let maxHeight: CGFloat = 8000
    private static let baseURL = URL(string: "https://cdn.jsdelivr.net/")!
    /// An exact version, so a new Mermaid release can't change what runs here.
    private static let library = "https://cdn.jsdelivr.net/npm/mermaid@11.17.2/dist/"

    private let webView: WKWebView
    private let window: NSWindow
    private var isLoaded = false
    private var loadWaiters: [CheckedContinuation<Void, Error>] = []

    override init() {
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: Self.maxWidth, height: 1000))
        // Snapshots need the view in a window; keep it far offscreen and out of screenshots.
        window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: Self.maxWidth, height: 1000),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.sharingType = .none
        window.contentView = webView
        window.orderBack(nil)
        super.init()
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.loadHTMLString(Self.page, baseURL: Self.baseURL)
    }

    /// JPEG of the rendered diagram.
    func render(_ source: String) async throws -> Data {
        try await waitForLoad()
        let result = try await webView.callAsyncJavaScript(
            "return await window.renderDiagram(source)",
            arguments: ["source": source],
            contentWorld: .page
        )
        guard let size = result as? [String: Any], let width = size["width"] as? Double,
            let height = size["height"] as? Double
        else {
            throw ToolError.failed("Diagram rendered with no size.")
        }
        if let error = size["error"] as? String {
            throw ToolError.failed("Mermaid error: \(error)")
        }
        let rect = NSRect(x: 0, y: 0, width: min(width, Self.maxWidth), height: min(max(height, 1), Self.maxHeight))
        webView.setFrameSize(NSSize(width: Self.maxWidth, height: rect.height))
        window.setContentSize(webView.frame.size)
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        configuration.afterScreenUpdates = true
        configuration.snapshotWidth = NSNumber(value: Double(rect.width * 2))  // Retina-sharp
        let image = try await webView.takeSnapshot(configuration: configuration)
        // JPEG because tool images are sent to Claude as image/jpeg. The diagram sits on an opaque dark card.
        guard let jpeg = ImageEncoding.jpeg(from: image, quality: 0.9) else {
            throw ToolError.failed("Couldn't encode the diagram.")
        }
        return jpeg
    }

    private func waitForLoad() async throws {
        if isLoaded { return }
        try await withCheckedThrowingContinuation { loadWaiters.append($0) }
    }

    /// Only the renderer page itself may load; a link in a diagram can't navigate the view somewhere else.
    nonisolated func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        MainActor.assumeIsolated {
            decisionHandler(navigationAction.request.url == Self.baseURL ? .allow : .cancel)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            isLoaded = true
            loadWaiters.forEach { $0.resume() }
            loadWaiters = []
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { failLoad(error) }
    }

    nonisolated func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        MainActor.assumeIsolated { failLoad(error) }
    }

    private func failLoad(_ error: Error) {
        loadWaiters.forEach { $0.resume(throwing: error) }
        loadWaiters = []
    }

    /// Dark theme to match the sidebar. `renderDiagram` loads Mermaid on first use, renders, and returns the SVG's size,
    /// or `{error}` with Mermaid's parse message or the reason it couldn't load. A failed load is retried next time.
    /// Diagram source can name image and CSS URLs, so the policy blocks everything but Mermaid's own scripts.
    private static let page = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' \(library); \
        style-src 'unsafe-inline'; img-src data:; font-src data:">
        <style>
          html, body { margin: 0; background: transparent; }
          #out { display: inline-block; padding: 16px; background: #1e1e22; }
          #out svg { display: block; max-width: \(Int(maxWidth) - 32)px; height: auto; }
        </style>
        <script>
          const withTimeout = (work, seconds, what) => Promise.race([
            work,
            new Promise((_, reject) => setTimeout(() => reject(new Error(what + " timed out")), seconds * 1000)),
          ]);
          let loading = null;
          const loadMermaid = () => loading ??= import("\(library)mermaid.esm.min.mjs").then(({ default: mermaid }) => {
            mermaid.initialize({ startOnLoad: false, theme: "dark", securityLevel: "strict",
              fontFamily: "-apple-system, BlinkMacSystemFont, sans-serif",
              flowchart: { htmlLabels: true, curve: "basis" } });
            return mermaid;
          }).catch(error => { loading = null; throw error; });
          let counter = 0;
          window.renderDiagram = async (source) => {
            const out = document.getElementById("out");
            try {
              const mermaid = await withTimeout(loadMermaid(), 20, "Loading Mermaid");
              const { svg } = await withTimeout(mermaid.render("d" + (counter++), source), 20, "Rendering");
              out.innerHTML = svg;
            } catch (e) {
              out.innerHTML = "";
              return { width: 0, height: 0, error: String(e && e.message || e) };
            }
            const box = out.getBoundingClientRect();
            return { width: Math.ceil(box.width), height: Math.ceil(box.height) };
          };
        </script>
        </head><body><div id="out"></div></body></html>
        """
}
