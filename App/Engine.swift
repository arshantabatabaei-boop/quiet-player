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

extension Array where Element == Video {
    /// YouTube sometimes leaves details out of one source and has them in the other.
    mutating func fillGaps(from other: [Video]) {
        for v in other {
            guard let i = firstIndex(where: { $0.id == v.id }) else { continue }
            var x = self[i]
            if x.channel.isEmpty, !v.channel.isEmpty { x.channel = v.channel; x.info = v.info }
            if x.info.count < v.info.count { x.info = v.info }
            if x.length.isEmpty { x.length = v.length }
            if x.avatar.isEmpty { x.avatar = v.avatar }
            if x != self[i] { self[i] = x }
        }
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
    private var expects = ""
    private var ask: Task<Void, Never>?
    @Published private(set) var asking = false

    init(role: String) {
        page = Page(role: role)
        page.onFailure = { [weak self] in self?.problem = $0; self?.loading = false }
    }

    func load(_ path: String, _ query: [String: String] = [:]) {
        videos = []; known = []; problem = nil; loading = true
        expects = query["list"].map { "list=" + $0 } ?? path
        attempt += 1
        let mine = attempt
        page.open(path, query)
        ask?.cancel(); asking = false
        Task {
            try? await Task.sleep(for: .seconds(4))
            if mine == attempt, videos.count < 12 { more() }
            try? await Task.sleep(for: .seconds(12))
            if mine == attempt { loading = false }
        }
    }
    func add(_ raw: Any?, page from: Any?) {
        // Ignore a late answer from the list that was open before.
        guard let from = from as? String, expects == "/" ? from.hasPrefix("/?") || from == "/" : from.contains(expects) else { return }
        let all = (raw as? [[String: Any]] ?? []).compactMap(Video.init)
        videos.fillGaps(from: all)
        let new = all.filter { known.insert($0.id).inserted }
        if !new.isEmpty { videos += new; loading = false; problem = nil }
    }
    /// Keeps asking until YouTube answers with new videos, up to eight times.
    func more() {
        guard !asking else { return }
        let before = videos.count
        asking = true
        ask = Task {
            for _ in 0..<8 where !Task.isCancelled && videos.count < before + 6 {
                page.run("window.__more && window.__more()")
                try? await Task.sleep(for: .seconds(1.2))
            }
            if !Task.isCancelled { asking = false }
        }
    }
}

enum Shelf: String, CaseIterable, Identifiable {
    case subscriptions = "Subscriptions", history = "History", liked = "Liked", later = "Watch later"
    var id: String { rawValue }
    var path: String { switch self { case .subscriptions: "/feed/subscriptions"; case .history: "/feed/history"; default: "/playlist" } }
    var query: [String: String] { switch self { case .liked: ["list": "LL"]; case .later: ["list": "WL"]; default: [:] } }
}

/// Kept apart from Engine so a ticking clock redraws only the time slider, never the lists.
@MainActor
final class Clock: ObservableObject {
    @Published var time = 0.0
    @Published var duration = 0.0
}

@MainActor
final class Engine: ObservableObject {
    let clock = Clock()
    let home = Feed(role: "home"), search = Feed(role: "search"), library = Feed(role: "library")
    @Published var face = ""
    @Published var shelf: Shelf?
    private var report: [String: Any] = [:]
    let player = Page(role: "player")
    @Published var signedIn: Bool?
    @Published var current: Video?
    @Published var related: [Video] = []
    @Published var playing = false
    @Published var blocked: String?
    @Published var mini = false
    private var relatedPage = ""

    init() {
        home.page.onMessage = { [weak self] m in
            self?.home.add(m["videos"], page: m["page"])
            if let s = m["signedIn"] as? Bool { self?.signedIn = s }
            if let f = m["face"] as? String, !f.isEmpty { self?.face = f }
            self?.note("home", m, self?.home)
        }
        search.page.onMessage = { [weak self] in self?.search.add($0["videos"], page: $0["page"]) }
        library.page.onMessage = { [weak self] in
            self?.library.add($0["videos"], page: $0["page"])
            self?.note("library", $0, self?.library)
        }
        player.onMessage = { [weak self] in self?.heard($0) }
        player.onFailure = { [weak self] in self?.blocked = $0 }
        home.load("/")
        let args = UserDefaults.standard // only set when launched for screenshots
        if let q = args.string(forKey: "search") { find(q) }
        if let v = args.string(forKey: "video") { play(Video(id: v, title: "Loading", channel: "")); mini = args.bool(forKey: "mini") }
    }

    func show(_ s: Shelf) { shelf = s; library.load(s.path, s.query) }

    func signOut() {
        close(); shelf = nil; face = ""
        let store = WKWebsiteDataStore.default()
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
            Task { @MainActor in self?.signedIn = false; self?.home.load("/") }
        }
    }

    /// Counts only, no titles, kept on the phone so a loading problem can be looked up over the cable or Wi-Fi.
    private func note(_ name: String, _ m: [String: Any], _ feed: Feed?) {
        guard let kinds = m["kinds"] else { return }
        report[name] = ["shown": feed?.videos.count ?? 0, "drawn": m["drawn"] ?? 0, "kinds": kinds, "signedIn": signedIn ?? false]
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: .prettyPrinted) else { return }
        try? data.write(to: URL.documentsDirectory.appending(path: "report.json"))
    }

    func find(_ q: String) { search.load("/results", ["search_query": q]) }

    func play(_ v: Video) {
        if v.id == current?.id { mini = false; return }
        current = v; related = []; relatedPage = ""; clock.time = 0; clock.duration = 0; blocked = nil; playing = true; mini = false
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
        clock.time = max(0, clock.duration > 0 ? min(t, clock.duration) : t)
        player.run("(v => { if (v) v.currentTime = \(clock.time) })(document.querySelector('video'))")
    }
    func pictureInPicture() { player.run("document.querySelector('video')?.webkitSetPresentationMode?.('picture-in-picture')") }
    func wentToBackground() { if playing { player.run("window.__resume && window.__resume()") } }

    private func heard(_ m: [String: Any]) {
        guard current != nil else { return }
        if let p = m["playing"] as? Bool, p != playing { playing = p }
        if let t = (m["time"] as? NSNumber)?.doubleValue { clock.time = t; if t > 0, blocked != nil { blocked = nil } }
        if let d = (m["duration"] as? NSNumber)?.doubleValue, d != clock.duration { clock.duration = d }
        if let b = m["blocked"] as? String { blocked = b; playing = false }
        if let n = m["now"] as? [String: Any], let v = Video(n) {
            if v.id != current?.id { current = v }
            else if v.title != current?.title || v.channel != current?.channel { current?.title = v.title; current?.channel = v.channel }
        }
        if let list = m["videos"] as? [[String: Any]] {
            let page = m["page"] as? String ?? ""
            if page != relatedPage { related = []; relatedPage = page }
            let have = Set(related.map(\.id) + [current?.id ?? ""])
            var seen = have
            let all = list.compactMap(Video.init)
            related.fillGaps(from: all)
            related += all.filter { seen.insert($0.id).inserted }
        }
    }
}
