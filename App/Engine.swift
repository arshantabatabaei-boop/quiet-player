import SwiftUI
import WebKit

struct Video: Identifiable, Equatable {
    let id: String
    var title: String, channel: String
    var info = "", length = "", avatar = ""
    var watched = 0.0

    init(id: String, title: String, channel: String) { self.id = id; self.title = title; self.channel = channel }
    init?(_ d: [String: Any]) {
        guard let id = d["id"] as? String, let title = d["title"] as? String else { return nil }
        self.init(id: id, title: title, channel: d["channel"] as? String ?? "")
        info = d["info"] as? String ?? ""
        length = d["length"] as? String ?? ""
        avatar = d["avatar"] as? String ?? ""
        watched = (d["watched"] as? NSNumber)?.doubleValue ?? 0
    }
}

/// One YouTube page. Home and search pages sit hidden behind the native lists and supply their data.
@MainActor
final class Page: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let web: WKWebView
    var onMessage: ([String: Any]) -> Void = { _ in }
    var onFailure: (String) -> Void = { _ in }

    init(role: String) {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        c.allowsPictureInPictureMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        let source = Bundle.main.url(forResource: "page", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        c.userContentController.addUserScript(WKUserScript(source: "window.__role='\(role)';\n" + source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 780), configuration: c)
        super.init()
        c.userContentController.add(self, name: "player")
        web.navigationDelegate = self
        web.underPageBackgroundColor = .black
        web.isUserInteractionEnabled = role == "account"
        web.allowsBackForwardNavigationGestures = role == "account"
        web.scrollView.contentInsetAdjustmentBehavior = role == "account" ? .automatic : .never
    }

    func open(_ path: String, _ query: [String: String] = [:]) {
        var u = URLComponents(string: "https://m.youtube.com" + path)!
        if !query.isEmpty { u.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        web.load(URLRequest(url: u.url!))
    }
    func run(_ js: String) { web.evaluateJavaScript(js + ";0") }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        if let body = m.body as? [String: Any] { onMessage(body) }
    }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(a.request.url?.path.hasPrefix("/shorts") == true ? .cancel : .allow)
    }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        if (e as NSError).code == NSURLErrorCancelled || (e as NSError).domain == "WebKitErrorDomain" { return }
        onFailure(e.localizedDescription)
    }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }
}

@MainActor
final class Feed: ObservableObject {
    @Published private(set) var videos: [Video] = []
    @Published var problem: String?
    @Published private(set) var loading = false
    let page: Page
    private var known = Set<String>()
    private var attempt = 0

    init(role: String) {
        page = Page(role: role)
        page.onFailure = { [weak self] in self?.problem = $0; self?.loading = false }
    }

    func load(_ path: String, _ query: [String: String] = [:]) {
        videos = []; known = []; problem = nil; loading = true
        attempt += 1
        let mine = attempt
        page.open(path, query)
        Task {
            try? await Task.sleep(for: .seconds(15))
            if mine == attempt, videos.isEmpty { loading = false }
        }
    }
    func add(_ raw: Any?) {
        let new = (raw as? [[String: Any]] ?? []).compactMap(Video.init).filter { known.insert($0.id).inserted }
        if !new.isEmpty { videos += new; loading = false; problem = nil }
    }
    func more() { page.run("window.__more && window.__more()") }
}

@MainActor
final class Engine: ObservableObject {
    let home = Feed(role: "home"), search = Feed(role: "search")
    let player = Page(role: "player")
    @Published var signedIn: Bool?
    @Published var current: Video?
    @Published var related: [Video] = []
    @Published var playing = false
    @Published var time = 0.0
    @Published var duration = 0.0
    @Published var blocked: String?
    @Published var mini = false
    private var relatedPage = ""

    init() {
        home.page.onMessage = { [weak self] m in
            self?.home.add(m["videos"])
            if let s = m["signedIn"] as? Bool { self?.signedIn = s }
        }
        search.page.onMessage = { [weak self] in self?.search.add($0["videos"]) }
        player.onMessage = { [weak self] in self?.heard($0) }
        player.onFailure = { [weak self] in self?.blocked = $0 }
        home.load("/")
        let args = UserDefaults.standard // only set when launched for screenshots
        if let q = args.string(forKey: "search") { find(q) }
        if let v = args.string(forKey: "video") { play(Video(id: v, title: "Loading", channel: "")); mini = args.bool(forKey: "mini") }
    }

    func find(_ q: String) { search.load("/results", ["search_query": q]) }

    func play(_ v: Video) {
        if v.id == current?.id { mini = false; return }
        current = v; related = []; relatedPage = ""; time = 0; duration = 0; blocked = nil; playing = true; mini = false
        player.open("/watch", ["v": v.id])
    }
    func close() {
        current = nil; related = []; playing = false
        player.web.load(URLRequest(url: URL(string: "about:blank")!))
    }
    func toggle() {
        playing.toggle()
        player.run(playing ? "document.querySelector('video')?.play()" : "document.querySelector('video')?.pause()")
    }
    func seek(_ t: Double) {
        time = max(0, duration > 0 ? min(t, duration) : t)
        player.run("(v => { if (v) v.currentTime = \(time) })(document.querySelector('video'))")
    }
    func pictureInPicture() { player.run("document.querySelector('video')?.webkitSetPresentationMode?.('picture-in-picture')") }
    func wentToBackground() { if playing { player.run("window.__resume && window.__resume()") } }

    private func heard(_ m: [String: Any]) {
        guard current != nil else { return }
        if let p = m["playing"] as? Bool, p != playing { playing = p }
        if let t = (m["time"] as? NSNumber)?.doubleValue { time = t; if t > 0 { blocked = nil } }
        if let d = (m["duration"] as? NSNumber)?.doubleValue { duration = d }
        if let b = m["blocked"] as? String { blocked = b; playing = false }
        if let n = m["now"] as? [String: Any], let v = Video(n) {
            if v.id != current?.id { current = v } else { current?.title = v.title; current?.channel = v.channel }
        }
        if let list = m["videos"] as? [[String: Any]] {
            let page = m["page"] as? String ?? ""
            if page != relatedPage { related = []; relatedPage = page }
            let have = Set(related.map(\.id) + [current?.id ?? ""])
            var seen = have
            related += list.compactMap(Video.init).filter { seen.insert($0.id).inserted }
        }
    }
}
