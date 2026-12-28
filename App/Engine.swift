import SwiftUI
import WebKit

struct Video: Identifiable, Equatable, Codable {
    let id: String
    var title: String, channel: String
    var info = "", length = "", avatar = ""
    var watched = 0.0
    var channelId = ""

    init(id: String, title: String, channel: String) { self.id = id; self.title = title; self.channel = channel }
    init?(_ d: [String: Any]) {
        guard let id = d["id"] as? String, let title = d["title"] as? String else { return nil }
        self.init(id: id, title: title, channel: d["channel"] as? String ?? "")
        info = d["info"] as? String ?? ""
        length = d["length"] as? String ?? ""
        avatar = d["avatar"] as? String ?? ""
        channelId = d["channelId"] as? String ?? ""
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

/// Tells the page there is no notch, so the picture may use the whole screen.
final class EdgeWebView: WKWebView {
    override var safeAreaInsets: UIEdgeInsets { .zero }
}

/// One YouTube page. Home and search pages sit hidden behind the native lists and supply their data.
@MainActor
final class Page: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let web: WKWebView
    var onMessage: ([String: Any]) -> Void = { _ in }
    var onFailure: (String) -> Void = { _ in }
    private let lean: Bool

    /// The hidden list pages only supply data. Without this they also download preview clips and every picture a second time.
    private static let savings = Task { @MainActor () -> WKContentRuleList? in
        let rules = #"[{"trigger":{"url-filter":".*","resource-type":["image","media","font"]},"action":{"type":"block"}},{"trigger":{"url-filter":"googlevideo\.com"},"action":{"type":"block"}}]"#
        return try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "lists-1", encodedContentRuleList: rules)
    }
    private var ruled = false
    private var opening: Task<Void, Never>?

    init(role: String) {
        lean = role != "player" && role != "account" && role != "saver"
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        c.allowsPictureInPictureMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        #if targetEnvironment(simulator)
        c.userContentController.addUserScript(WKUserScript(source: Self.silence, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        #endif
        // api.js goes first: it needs the page's untouched JSON reader.
        let source = (role == "home" ? ["api", "page"] : role == "saver" ? ["grab", "page"] : ["page"]).map { Bundle.main.url(forResource: $0, withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" }.joined(separator: "\n")
        c.userContentController.addUserScript(WKUserScript(source: "window.__role='\(role == "saver" ? "player" : role)';\n" + source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let frame = CGRect(x: 0, y: 0, width: 390, height: 780)
        web = role == "player" ? EdgeWebView(frame: frame, configuration: c) : WKWebView(frame: frame, configuration: c)
        super.init()
        c.userContentController.add(self, name: "player")
        web.navigationDelegate = self
        web.underPageBackgroundColor = .black
        web.isUserInteractionEnabled = role == "account"
        web.allowsBackForwardNavigationGestures = role == "account"
        web.scrollView.contentInsetAdjustmentBehavior = role == "account" ? .automatic : .never
    }

    #if targetEnvironment(simulator)
    /// The simulator plays through the Mac's speakers. Nothing in it may make a sound, whatever the page asks for.
    private static let silence = """
    (() => {
      const P = HTMLMediaElement.prototype, muted = Object.getOwnPropertyDescriptor(P, 'muted'), volume = Object.getOwnPropertyDescriptor(P, 'volume'), play = P.play;
      const hush = e => { if (e instanceof HTMLMediaElement) { if (!muted.get.call(e)) muted.set.call(e, true); if (volume.get.call(e) > 0) volume.set.call(e, 0); } };
      Object.defineProperty(P, 'muted', { configurable: true, get: () => false, set() { hush(this); } });
      Object.defineProperty(P, 'volume', { configurable: true, get: () => 1, set() { hush(this); } });
      P.play = function () { hush(this); return play.call(this); };
      for (const t of ['loadstart', 'loadedmetadata', 'play', 'playing', 'volumechange', 'timeupdate']) window.addEventListener(t, e => hush(e.target), true);
      window.__reallySilent = e => muted.get.call(e) && volume.get.call(e) === 0;
      delete window.AudioContext; delete window.webkitAudioContext;
    })();
    """
    #endif

    func open(_ path: String, _ query: [String: String] = [:]) {
        var u = URLComponents(string: "https://m.youtube.com" + path)!
        if !query.isEmpty { u.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        let request = URLRequest(url: u.url!)
        guard lean, !ruled else { web.load(request); return }
        opening?.cancel()
        opening = Task {
            let rules = await Page.savings.value
            if Task.isCancelled { return }
            if let rules, !ruled { web.configuration.userContentController.add(rules) }
            ruled = true
            web.load(request)
        }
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
    private var path = "", query: [String: String] = [:]
    private var fresh = false // false while the list on screen is still last time's
    private var began = Date.distantPast
    private(set) var retries = 0
    private let memory: URL? // home remembers its list, so the app opens with videos instead of a spinner

    init(role: String) {
        page = Page(role: role)
        memory = role == "home" ? URL.cachesDirectory.appending(path: "home.json") : nil
        page.onFailure = { [weak self] in self?.problem = $0; self?.loading = false }
        if let memory, let d = try? Data(contentsOf: memory), let old = try? JSONDecoder().decode([Video].self, from: d) { videos = old }
    }

    func load(_ path: String, _ query: [String: String] = [:], expecting: String? = nil) {
        if memory == nil { videos = [] }
        self.path = path; self.query = query
        known = []; problem = nil; loading = true; fresh = false; retries = 0; began = Date()
        expects = expecting ?? query["list"].map { "list=" + $0 } ?? path
        attempt += 1
        let mine = attempt
        page.open(path, query)
        ask?.cancel(); asking = false
        Task {
            try? await Task.sleep(for: .seconds(4))
            if mine == attempt, fresh, videos.count < 12 { more() }
            // YouTube's page sometimes hangs. Ask again instead of waiting for someone to reopen the app.
            try? await Task.sleep(for: .seconds(3))
            // Only when it is truly stuck: restarting a page that is slow but moving would make it slower.
            var before = page.web.estimatedProgress
            if mine == attempt, !fresh, before < 0.2 { again(); before = 0 }
            for _ in 0..<3 {
                try? await Task.sleep(for: .seconds(8))
                guard mine == attempt, !fresh else { break }
                let now = page.web.estimatedProgress
                if now <= before, retries < 2 { again(); before = 0 } else { before = now }
            }
            if mine == attempt { loading = false }
        }
    }
    private func again() { retries += 1; problem = nil; loading = true; page.open(path, query) }
    /// Back in the app and the list never arrived: start over at once.
    func wake() { if !path.isEmpty, !fresh, Date().timeIntervalSince(began) > 5 { load(path, query, expecting: expects) } }
    func forget() { videos = []; known = []; if let memory { try? FileManager.default.removeItem(at: memory) } }
    func remember() {
        guard let memory, fresh, !videos.isEmpty else { return }
        try? JSONEncoder().encode(Array(videos.prefix(40))).write(to: memory, options: .atomic)
    }
    func add(_ raw: Any?, page from: Any?) {
        // Ignore a late answer from the list that was open before.
        guard let from = from as? String, expects == "/" ? from.hasPrefix("/?") || from == "/" : from.contains(expects) else { return }
        let all = (raw as? [[String: Any]] ?? []).compactMap(Video.init)
        guard !all.isEmpty else { return }
        if !fresh { fresh = true; videos = []; known = [] } // the new list takes over from last time's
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

/// 1 is normal volume. The tones are in decibels.
struct Sound: Codable, Equatable {
    var boost = 1.0, bass = 0.0, mid = 0.0, treble = 0.0
    var flat: Bool { self == Sound() }
}

struct Quality: Identifiable, Equatable { let id: String, label: String }
struct Actions: Equatable { var ready = false, liked = false, disliked = false, subscribed = false, likes = "" }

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
    let home = Feed(role: "home"), library = Feed(role: "library")
    let tube: Tube, results: Listing
    let blocker = Blocker()
    let saver = Saver()
    @Published var downloading: Video?
    @Published var queue: [Video] = []
    @Published var saving: Video?
    @Published var channelShown: ChannelRef?
    @Published var watch = WatchInfo()
    @Published var filters = SearchFilters()
    @Published var said: String? // a short line over the picture, such as "Skipped sponsor"
    @Published var skipSponsors = UserDefaults.standard.object(forKey: "skipSponsors") as? Bool ?? true { didSet { UserDefaults.standard.set(skipSponsors, forKey: "skipSponsors") } }
    /// Minutes chosen for the sleep timer: 0 is off, -1 is the end of this video.
    @Published private(set) var sleep = 0
    private var sleepAt: Date?
    private var sponsors: [ClosedRange<Double>] = [], skipped = Set<Double>()
    private var quiet: Task<Void, Never>?
    @Published var face = ""
    @Published var name = ""
    @Published var handle = ""
    @Published var qualities: [Quality] = []
    @Published var quality = UserDefaults.standard.string(forKey: "quality") ?? "best"
    @Published var height = 0
    @Published var speed = 1.0
    @Published var fill = UserDefaults.standard.object(forKey: "fill") as? Bool ?? true
    var wide = false
    private var checking = false
    @Published var actions = Actions()
    @Published var shelf: Shelf?
    private var report: [String: Any] = [:]
    private let launched = Date()
    private var tapped: Date?
    private var starts: [Double] = []
    let player = Page(role: "player")
    @Published var signedIn: Bool?
    @Published var current: Video? { didSet { if current?.id != oldValue?.id { countDislikes(); lookUp() } } }
    /// An estimate from Return YouTube Dislike, since YouTube hides the real number.
    @Published var dislikes: Int?
    let unfinished = Unfinished()
    let stats = Stats()
    @Published var limitHit = false
    @Published var linkProblem: String?
    @Published private(set) var sound = UserDefaults.standard.data(forKey: "sound").flatMap { try? JSONDecoder().decode(Sound.self, from: $0) } ?? Sound()
    private var startAt: Double?
    @Published var related: [Video] = []
    @Published var playing = false
    @Published var blocked: String?
    @Published var mini = false
    private var relatedPage = ""

    init() {
        tube = Tube(home.page.web); results = Listing(tube)
        home.page.onMessage = { [weak self] m in
            self?.home.add(m["videos"], page: m["page"])
            if let s = m["signedIn"] as? Bool { self?.signedIn = s }
            if let f = m["face"] as? String, !f.isEmpty { self?.face = f }
            if let n = m["name"] as? String, !n.isEmpty { self?.name = n; self?.handle = m["handle"] as? String ?? "" }
            if let c = m["searchCheck"] { self?.report["search"] = c; self?.saveReport() }
            if let c = m["accountCheck"] as? String { self?.report["account"] = c; self?.saveReport() }
            if let self, self.report["feedSeconds"] == nil, m["videos"] != nil { self.report["feedRetries"] = self.home.retries; self.home.remember(); self.report["feedSeconds"] = Date().timeIntervalSince(self.launched); self.report["version"] = Bundle.main.infoDictionary?["CFBundleShortVersionString"]; self.saveReport() }
            self?.note("home", m, self?.home)
        }
        library.page.onMessage = { [weak self] in
            self?.library.add($0["videos"], page: $0["page"])
            self?.note("library", $0, self?.library)
        }
        player.onMessage = { [weak self] in self?.heard($0) }
        player.onFailure = { [weak self] in self?.blocked = $0 }
        home.load("/")
        let args = UserDefaults.standard // only set when launched for screenshots
        if args.bool(forKey: "halfway") { unfinished.sample() }
        if args.bool(forKey: "stats") { stats.sample() }
        if args.bool(forKey: "download") { downloading = Video(id: "aqz-KE-bpKQ", title: "Test", channel: "") }
        if let c = args.string(forKey: "channel") { channelShown = ChannelRef(id: c, name: "") }
        if let q = args.string(forKey: "search") { find(q) }
        if let v = args.string(forKey: "video") { play(Video(id: v, title: "Loading", channel: "")); mini = args.bool(forKey: "mini") }
        if args.bool(forKey: "frame") { // layout check: a solid block stands in for the picture
            checking = true
            Task {
                try? await Task.sleep(for: .seconds(6))
                player.run("(() => { const s = document.createElement('style'); s.textContent = 'video{background:#0c6!important;object-position:9999px 0!important;object-fit:none!important}'; document.documentElement.append(s) })()")
                if args.bool(forKey: "unfixed") { player.run("document.querySelectorAll('[data-up]').forEach(e => { delete e.dataset.up })") }
                blocked = nil; signedIn = true; actions = Actions(ready: true, likes: "111K")
                if args.bool(forKey: "sideways") { turn(true) }
            }
        }
    }

    func show(_ s: Shelf) { shelf = s; library.load(s.path, s.query) }

    func signOut() {
        close(); unfinished.clear(); stats.clear(); home.forget(); shelf = nil; face = ""; name = ""; handle = ""
        let store = WKWebsiteDataStore.default()
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
            Task { @MainActor in self?.signedIn = false; self?.home.load("/") }
        }
    }

    /// Counts only, no titles, kept on the phone so a loading problem can be looked up over the cable or Wi-Fi.
    private func note(_ name: String, _ m: [String: Any], _ feed: Feed?) {
        guard let kinds = m["kinds"] else { return }
        report[name] = ["shown": feed?.videos.count ?? 0, "drawn": m["drawn"] ?? 0, "kinds": kinds, "signedIn": signedIn ?? false]
        saveReport()
    }
    private func saveReport() {
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: .prettyPrinted) else { return }
        try? data.write(to: URL.documentsDirectory.appending(path: "report.json"))
    }

    private(set) var searched = ""
    func find(_ q: String) {
        searched = q
        if case .video(let id, let at)? = Link(q) { play(Video(id: id, title: "", channel: ""), at: at); return } // a pasted link just plays
        results.open("search", ["query": q, "params": filters.code])
    }
    func enqueue(_ v: Video, first: Bool) {
        if current == nil { play(v); return }
        queue.removeAll { $0.id == v.id }
        if first { queue.insert(v, at: 0) } else { queue.append(v) }
        say(first ? "Plays next" : "Added to queue")
    }
    func playAll(_ all: [Video]) { guard let v = all.first else { return }; play(v); queue = Array(all.dropFirst()) }
    func playNext() { if !queue.isEmpty { play(queue.removeFirst()) } }
    func say(_ t: String) {
        quiet?.cancel(); said = t
        quiet = Task { try? await Task.sleep(for: .seconds(1.6)); if !Task.isCancelled { said = nil } }
    }
    func setSleep(_ minutes: Int) { sleep = minutes; sleepAt = minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil }
    private func dozeOff() { setSleep(0); playing = false; player.run("document.querySelector('video')?.pause()") }
    /// Chapters, comments and sponsor times for the open video.
    private func lookUp() {
        watch = WatchInfo(); sponsors = []; skipped = []
        guard let id = current?.id else { return }
        Task { if let w: WatchInfo = try? await tube.ask("watch", ["id": id]), current?.id == id { watch = w } }
        Task { let s = await Tube.sponsors(id); if current?.id == id { sponsors = s } }
    }
    func openChannel(_ v: Video) { if !v.channelId.isEmpty { channelShown = ChannelRef(id: v.channelId, name: v.channel) } }
    /// False when YouTube refused.
    func subscribe(_ id: String, _ on: Bool) async -> Bool {
        do { try await tube.run("subscribe", ["id": id, "on": on]) } catch { linkProblem = error.localizedDescription; return false }
        if id == current?.channelId { actions.subscribed = on; player.run("window.__subscribed && window.__subscribed(\(on))") }
        return true
    }
    /// Twice the speed while a finger rests on the picture.
    func rush(_ on: Bool) { player.run("window.__setSpeed && window.__setSpeed(\(on ? 2 : speed))"); quiet?.cancel(); said = on ? "2× speed" : nil }

    func play(_ v: Video) { play(v, at: nil) }
    func play(_ v: Video, at: Double?) {
        if v.id == current?.id { mini = false; if let at { seek(at) }; return }
        qualities = []; height = 0; speed = 1; actions = Actions()
        current = v; related = []; relatedPage = ""; clock.time = 0; clock.duration = 0; blocked = nil; playing = true; mini = false
        tapped = Date()
        startAt = at ?? unfinished.start(of: v.id)
        load(v.id)
    }
    private func load(_ id: String) {
        player.open("/watch", ["v": id].merging(startAt.map { ["t": "\(Int($0))s"] } ?? [:]) { a, _ in a })
    }
    /// A link from the share sheet: quietplayer://play?u=...
    func open(_ u: URL) {
        guard u.scheme == "quietplayer", let s = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "u" })?.value else { return }
        switch Link(s) {
        case .video(let id, let at): play(Video(id: id, title: "", channel: ""), at: at)
        case .short: linkProblem = "That link is a Short, and this app leaves Shorts out."
        case nil: linkProblem = "That isn’t a link to a YouTube video."
        }
    }
    func setSound(_ s: Sound) {
        guard s != sound else { return }
        sound = s
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: "sound")
        applySound()
    }
    private func applySound() { player.run("window.__sound && window.__sound(\(sound.boost), \(sound.bass), \(sound.mid), \(sound.treble))") }
    /// The page can't let go of the sound once it is processed, so going back to normal reopens the video at the same spot.
    func resetSound() {
        guard !sound.flat else { return }
        sound = Sound(); UserDefaults.standard.removeObject(forKey: "sound")
        if let v = current { startAt = clock.time; playing = true; load(v.id) }
    }
    func keepWatching() { stats.allowToday(); limitHit = false; playing = true; player.run("document.querySelector('video')?.play()") }
    private func countDislikes() {
        dislikes = nil
        guard let id = current?.id, let url = URL(string: "https://returnyoutubedislikeapi.com/votes?videoId=\(id)") else { return }
        Task {
            guard let (d, r) = try? await Self.plain.data(from: url), (r as? HTTPURLResponse)?.statusCode == 200,
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let n = (j["dislikes"] as? NSNumber)?.intValue,
                  n > 0 || (j["likes"] as? NSNumber)?.intValue ?? 0 > 0, current?.id == id else { return }
            dislikes = n
        }
    }
    private static let plain = URLSession(configuration: .ephemeral) // no cookies, only the video's id is sent
    func setQuality(_ q: String) {
        quality = q
        UserDefaults.standard.set(q, forKey: "quality")
        player.run("window.__setQuality && window.__setQuality('\(q)')")
    }
    func setSpeed(_ s: Double) { speed = s; player.run("window.__setSpeed && window.__setSpeed(\(s))") }
    /// Full screen fills the whole display; upright always shows the whole picture.
    func applyFit() { player.run("document.documentElement.style.setProperty('--fit', '\(wide && fill ? "cover" : "contain")')") }
    @Published var captions = UserDefaults.standard.bool(forKey: "captions")
    func setCaptions(_ on: Bool) {
        captions = on; UserDefaults.standard.set(on, forKey: "captions")
        player.run("window.__captions && window.__captions(\(on))")
    }
    func toggleFill() { fill.toggle(); UserDefaults.standard.set(fill, forKey: "fill"); applyFit() }
    func turn(_ landscape: Bool) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscapeRight : .portrait))
    }
    func press(_ what: String) { player.run("window.__press && window.__press('\(what)')") }
    func openChannel() {
        if let v = current { openChannel(v) }
    }
    func close() {
        current = nil; related = []; playing = false; limitHit = false; queue = []; setSleep(0)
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
    func cameBack() { home.wake() }
    func wentToBackground() { stats.save(); home.remember(); if playing { player.run("window.__resume && window.__resume()") } }

    private func heard(_ m: [String: Any]) {
        guard current != nil else { return }
        if let p = m["playing"] as? Bool, p != playing { playing = p }
        if m["qualities"] != nil { applyFit(); if captions { setCaptions(true) }; if !sound.flat { applySound() } }
        if let t = (m["time"] as? NSNumber)?.doubleValue { clock.time = t
            if t > 0, let from = tapped { tapped = nil; starts = Array((starts + [Date().timeIntervalSince(from)]).suffix(10)); report["videoStartSeconds"] = starts; saveReport() }
            if t > 0, blocked != nil { blocked = nil } }
        if let d = (m["duration"] as? NSNumber)?.doubleValue, d != clock.duration { clock.duration = d }
        // The id check drops late ticks from the video that was open before.
        if let id = m["id"] as? String, let v = current, id == v.id, clock.duration > 0 {
            if let from = startAt { startAt = nil; if clock.time < from - 3, from < clock.duration { seek(from) } }
            if m["ended"] as? Bool == true {
                unfinished.remove(id)
                if sleep == -1 { dozeOff() } else if !queue.isEmpty { playNext(); return }
            }
            if let s = sleepAt, Date() >= s { dozeOff() }
            if skipSponsors, playing, let part = sponsors.first(where: { $0.lowerBound <= clock.time && clock.time < $0.upperBound - 1 }), skipped.insert(part.lowerBound).inserted { // once each, so you can go back and watch it
                seek(min(part.upperBound, clock.duration)); say("Skipped sponsor")
            }
            stats.tick(channel: v.channel, playing: playing)
            if playing, stats.over() { limitHit = true; playing = false; player.run("document.querySelector('video')?.pause()") }
            unfinished.note(id: id, title: v.title, channel: v.channel, time: clock.time, duration: clock.duration)
        }
        if let b = m["blocked"] as? String, !checking { blocked = b; playing = false }
        if let n = m["now"] as? [String: Any], let v = Video(n) {
            if v.id != current?.id { current = v }
            else if v.title != current?.title || v.channel != current?.channel || v.channelId != current?.channelId {
                current?.title = v.title; current?.channel = v.channel; current?.channelId = v.channelId
            }
        }
        if let q = m["qualities"] as? [[String: String]] {
            let all = q.map { Quality(id: $0["id"] ?? "", label: $0["label"] ?? "") }
            if all != qualities { qualities = all }
            height = (m["height"] as? NSNumber)?.intValue ?? 0
            if let page = m["quality"] as? String, page != quality { setQuality(quality) }
        }
        if let a = m["actions"] as? [String: Any] {
            let new = Actions(ready: true, liked: a["liked"] as? Bool ?? false, disliked: a["disliked"] as? Bool ?? false, subscribed: a["subscribed"] as? Bool ?? false, likes: a["likes"] as? String ?? "")
            if new != actions { actions = new }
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

struct SearchFilters: Equatable {
    enum Kind: Int, CaseIterable { case videos = 1, channels = 2, playlists = 3; var name: String { ["Videos", "Channels", "Playlists"][rawValue - 1] } }
    enum Length: Int, CaseIterable { case any = 0, short = 4, medium = 5, long = 2; var name: String { switch self { case .any: "Any length"; case .short: "Under 3 min"; case .medium: "3 to 20 min"; case .long: "Over 20 min" } } }
    enum When: Int, CaseIterable { case any = 0, today = 2, week = 3, month = 4, year = 5; var name: String { switch self { case .any: "Any time"; case .today: "Today"; case .week: "This week"; case .month: "This month"; case .year: "This year" } } }
    var kind = Kind.videos, length = Length.any, when = When.any, popular = false
    /// YouTube's own filter code: a tiny protobuf, field 1 is the order and field 2 holds the filters.
    var code: String {
        var inner: [UInt8] = []
        if when != .any, kind == .videos { inner += [0x08, UInt8(when.rawValue)] }
        inner += [0x10, UInt8(kind.rawValue)]
        if length != .any, kind == .videos { inner += [0x18, UInt8(length.rawValue)] }
        return Data((popular ? [0x08, 0x03] : []) + [0x12, UInt8(inner.count)] + inner).base64EncodedString()
    }
}
