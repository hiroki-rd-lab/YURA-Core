import AppKit
import WebKit

/// Displays only local, enumerated templates. There is no script message bridge or base file URL.
@MainActor
final class ResearchPreview: NSObject, WKNavigationDelegate {
    private var window: NSWindow?
    private(set) var view: WKWebView?

    func show(title: String, html: String) async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let filters = ["http", "https", "ws", "wss", "file", "ftp"].map { scheme in
            ["trigger": ["url-filter": "^\(scheme):"], "action": ["type": "block"]]
        }
        let ruleJSON = String(decoding: try JSONSerialization.data(withJSONObject: filters), as: UTF8.self)
        guard let rules = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "org.yuracore.research.preview.v1", encodedContentRuleList: ruleJSON
        ) else { throw CocoaError(.featureUnsupported) }
        try Task.checkCancellation()
        configuration.userContentController.add(rules)
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        let present = window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 640),
                                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        present.isReleasedWhenClosed = false
        present.minSize = .init(width: 320, height: 330)
        present.title = title
        present.contentView = web
        present.center()
        window = present
        view = web
        web.loadHTMLString(html, baseURL: nil)
        present.makeKeyAndOrderFront(nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.request.url?.absoluteString == "about:blank", action.targetFrame?.isMainFrame == true,
           action.navigationType == .other { return .allow }
        return .cancel
    }

    func close() {
        window?.orderOut(nil)
        view?.stopLoading()
        window = nil
        view = nil
    }
}
