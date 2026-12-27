import SwiftUI
import WebKit

/// Test version: proves sign-in, ad removal and locked-screen audio.
struct TestScreen: View {
    @ObservedObject var page: PageModel

    var body: some View {
        VStack(spacing: 0) {
            WebView(view: page.web).ignoresSafeArea(edges: .horizontal)
            HStack {
                Button { page.web.goBack() } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Back")
                Spacer()
                Text(page.status).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button { page.home() } label: { Image(systemName: "house") }
                    .accessibilityLabel("Home")
            }
            .font(.title3)
            .padding(.horizontal, 24)
            .frame(height: 48)
        }
        .background(.black)
    }
}

struct WebView: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor
final class PageModel: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    @Published var status = "Loading"
    let web: WKWebView
    private var wasPlaying = false

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        if let url = Bundle.main.url(forResource: "page", withExtension: "js"),
           let source = try? String(contentsOf: url, encoding: .utf8) {
            config.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(self, name: "player")
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.isOpaque = false
        web.backgroundColor = .black
        home()
    }

    func home() { web.load(URLRequest(url: URL(string: "https://m.youtube.com/")!)) }

    func keepPlaying() {
        guard wasPlaying else { return }
        web.evaluateJavaScript("window.__resume && window.__resume()")
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if let playing = body["playing"] as? Bool {
            wasPlaying = playing
            status = playing ? "Playing" : "Paused"
        }
    }

    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let isShort = action.request.url?.path.hasPrefix("/shorts") ?? false
        decisionHandler(isShort ? .cancel : .allow)
    }

    func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) {
        if !wasPlaying { status = "Ready" }
    }

    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { status = error.localizedDescription }
    }

    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }
}
