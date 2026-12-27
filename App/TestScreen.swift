import SwiftUI
import WebKit

struct TestScreen: View {
    @ObservedObject var page: PageModel

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.06).ignoresSafeArea()
            // Below the clock, but running under the home indicator.
            WebView(view: page.web).ignoresSafeArea(edges: .bottom)
            if let problem = page.problem {
                VStack(spacing: 16) {
                    Text(problem).multilineTextAlignment(.center)
                    Button("Try again") { page.retry() }.buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.06, green: 0.06, blue: 0.06))
            }
        }
    }
}

struct WebView: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor
final class PageModel: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate {
    @Published var problem: String?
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
        web.scrollView.showsVerticalScrollIndicator = false
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        web.addGestureRecognizer(pan)
        home()
    }

    func home() { web.load(URLRequest(url: URL(string: "https://m.youtube.com/")!)) }

    func retry() {
        problem = nil
        if web.url == nil { home() } else { web.reload() }
    }

    // MARK: Swipe down on the video to close it

    private var isWatching: Bool { web.url?.path == "/watch" }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer, isWatching, web.bounds.width < web.bounds.height else { return false }
        let v = pan.velocity(in: web), start = pan.location(in: web)
        // Only the header and video at the top, so the list below still scrolls.
        let videoBottom = web.safeAreaInsets.top + 48 + web.bounds.width * 9 / 16
        return v.y > 0 && v.y > abs(v.x) * 1.5 && start.y < videoBottom
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other === web.scrollView.panGestureRecognizer
    }

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        let y = max(0, pan.translation(in: web.superview).y), height = web.bounds.height
        switch pan.state {
        case .changed:
            let scale = 1 - min(y / height, 1) * 0.15
            web.transform = CGAffineTransform(translationX: 0, y: y).scaledBy(x: scale, y: scale)
            web.layer.cornerRadius = min(y / 4, 40)
            web.clipsToBounds = true
        case .ended where y > height * 0.18 || pan.velocity(in: web.superview).y > 900:
            UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut) {
                self.web.transform = CGAffineTransform(translationX: 0, y: height)
            } completion: { _ in
                self.web.evaluateJavaScript("document.querySelector('video')?.pause()")
                if self.web.canGoBack { self.web.goBack() } else { self.home() }
                self.web.transform = .identity
                self.web.layer.cornerRadius = 0
                self.web.alpha = 0
                UIView.animate(withDuration: 0.25, delay: 0.1) { self.web.alpha = 1 }
            }
        case .ended, .cancelled, .failed:
            UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
                self.web.transform = .identity
                self.web.layer.cornerRadius = 0
            }
        default: break
        }
    }

    func keepPlaying() {
        guard wasPlaying else { return }
        web.evaluateJavaScript("window.__resume && window.__resume()")
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if let playing = body["playing"] as? Bool {
            wasPlaying = playing
        }
    }

    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let isShort = action.request.url?.path.hasPrefix("/shorts") ?? false
        decisionHandler(isShort ? .cancel : .allow)
    }

    func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) {
        problem = nil
    }

    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { problem = error.localizedDescription }
    }

    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }
}
