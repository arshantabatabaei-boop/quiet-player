import SwiftUI
import WebKit
import CryptoKit

struct Chapter: Decodable, Identifiable, Equatable { let title: String, time: Double, picture: String; var id: Double { time } }
struct WatchInfo: Decodable, Equatable {
    var comments = "", chapters: [Chapter] = [], transcript = "", subscribers = "", avatar = "", channelId = "", views = "", date = "", about = ""
}
struct Comment: Decodable, Identifiable, Equatable {
    let id: String, text: String, when: String, author: String, authorId: String, avatar: String
    let creator: Bool; var likes: String; var liked: Bool; let pinned: Bool, hearted: Bool
    let replies: String, more: String, like: String, unlike: String, reply: String
}
struct CommentPage: Decodable { let items: [Comment], next: String; var count: String?, create: String?, sorts: [Choice]? }
struct Choice: Decodable, Identifiable, Equatable { let title: String, token: String; var on: Bool; var id: String { title } }
struct ChannelInfo: Decodable, Equatable {
    struct Tab: Decodable, Equatable { let title: String, params: String }
    let id: String, name: String, handle: String, facts: String, about: String, avatar: String, banner: String
    var subscribed: Bool; let tabs: [Tab]
}
struct PlaylistRef: Decodable, Identifiable, Hashable { let id: String, title: String, count: String, picture: String }
struct ChannelRef: Decodable, Identifiable, Equatable { let id: String, name: String; var avatar = "", facts = "" }
struct ListPage: Decodable { let videos: [Video]; var lists: [PlaylistRef]?, channels: [ChannelRef]?, next: String?, sorts: [Choice]? }
struct Nothing: Decodable {}

struct Plain: LocalizedError { let text: String; init(_ t: String) { text = t }; var errorDescription: String? { text } }

/// Calls the functions in api.js inside the hidden home page, which holds the sign-in.
@MainActor
final class Tube {
    private let web: WKWebView
    init(_ web: WKWebView) { self.web = web }

    func ask<T: Decodable>(_ name: String, _ args: [String: Any] = [:]) async throws -> T {
        for attempt in 0..<8 {
            do {
                let r = try await web.callAsyncJavaScript("if (!window.__yt || !window.ytcfg?.get?.('INNERTUBE_CONTEXT')) throw Error('not ready'); return JSON.stringify(await window.__yt[name](args))",
                                                          arguments: ["name": name, "args": args], contentWorld: .page)
                guard let s = r as? String else { throw Plain("YouTube sent an empty answer.") }
                return try JSONDecoder().decode(T.self, from: Data(s.utf8))
            } catch let e as Plain { throw e } catch let e as DecodingError { print(e); throw Plain("YouTube changed something this app doesn’t understand yet.") } catch {
                let why = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                guard why.contains("not ready"), attempt < 7 else { throw Plain(why.replacingOccurrences(of: "Error: ", with: "")) }
                try await Task.sleep(for: .seconds(1)) // the page is still opening
            }
        }
        throw Plain("YouTube is still loading. Try again in a moment.")
    }
    func visitor() async -> String {
        (try? await web.callAsyncJavaScript("return window.ytcfg?.get?.('INNERTUBE_CONTEXT')?.client?.visitorData || ''", contentWorld: .page)) as? String ?? ""
    }
    func run(_ name: String, _ args: [String: Any]) async throws { let _: Nothing = try await ask(name, args) }

    /// Sponsored parts, from SponsorBlock. Only the first characters of a scrambled video id are sent.
    static func sponsors(_ id: String) async -> [ClosedRange<Double>] {
        struct Part: Decodable { let segment: [Double], actionType: String? }
        struct Hit: Decodable { let videoID: String, segments: [Part] }
        let hash = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined().prefix(4)
        guard let u = URL(string: "https://sponsor.ajay.app/api/skipSegments/\(hash)?categories=%5B%22sponsor%22%5D"),
              let (d, r) = try? await URLSession(configuration: .ephemeral).data(from: u), (r as? HTTPURLResponse)?.statusCode == 200,
              let all = try? JSONDecoder().decode([Hit].self, from: d) else { return [] }
        return (all.first { $0.videoID == id }?.segments ?? []).filter { $0.actionType ?? "skip" == "skip" && $0.segment.count == 2 && $0.segment[1] > $0.segment[0] + 1 }
            .map { $0.segment[0]...$0.segment[1] }.sorted { $0.lowerBound < $1.lowerBound }
    }
}

/// A list YouTube sends in pages: search results, a channel's videos, a playlist.
@MainActor
final class Listing: ObservableObject {
    @Published private(set) var videos: [Video] = []
    @Published private(set) var lists: [PlaylistRef] = []
    @Published private(set) var channels: [ChannelRef] = []
    @Published private(set) var sorts: [Choice] = []
    @Published private(set) var loading = false
    @Published private(set) var problem: String?
    private let tube: Tube
    private var next = "", kind = "", job: Task<Void, Never>?
    var by: ChannelRef? // fills in the name on a channel's own page, where YouTube leaves it out
    init(_ tube: Tube) { self.tube = tube }

    func open(_ name: String, _ args: [String: Any], keepSorts: Bool = false) {
        job?.cancel(); videos = []; lists = []; channels = []; next = ""; problem = nil; loading = true
        kind = name == "search" ? "search" : "browse"
        if !keepSorts { sorts = [] }
        job = Task {
            do {
                let p: ListPage = try await tube.ask(name, args)
                if Task.isCancelled { return }
                take(p); if !keepSorts { sorts = p.sorts ?? [] }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            if !Task.isCancelled { loading = false }
        }
    }
    func sort(_ c: Choice) {
        for i in sorts.indices { sorts[i].on = sorts[i].id == c.id }
        open("more", ["token": c.token, "kind": "browse"], keepSorts: true)
    }
    func more() {
        guard !loading, !next.isEmpty else { return }
        loading = true
        let token = next
        job = Task {
            if let p: ListPage = try? await tube.ask("more", ["token": token, "kind": kind]), !Task.isCancelled { next = ""; take(p) }
            if !Task.isCancelled { loading = false }
        }
    }
    private func take(_ p: ListPage) {
        let have = Set(videos.map(\.id)), haveLists = Set(lists.map(\.id))
        videos += p.videos.filter { !have.contains($0.id) }.map { v in
            guard v.channel.isEmpty, let by else { return v }
            var x = v; x.channel = by.name; x.channelId = by.id; if x.avatar.isEmpty { x.avatar = by.avatar }; return x
        }
        lists += (p.lists ?? []).filter { !haveLists.contains($0.id) }
        if let c = p.channels, !c.isEmpty { channels = c }
        next = p.next ?? ""
    }
}

/// Channels and words you never want to see. Kept on this phone.
@MainActor
final class Blocker: ObservableObject {
    @Published private(set) var channels: [String] { didSet { store.set(channels, forKey: "blockedChannels") } }
    @Published private(set) var words: [String] { didSet { store.set(words, forKey: "blockedWords") } }
    private let store: UserDefaults
    init(store: UserDefaults = .standard) {
        self.store = store
        channels = store.stringArray(forKey: "blockedChannels") ?? []; words = store.stringArray(forKey: "blockedWords") ?? []
    }
    func hides(title: String, channel: String) -> Bool {
        if channels.contains(where: { $0.caseInsensitiveCompare(channel) == .orderedSame }) { return true }
        return words.contains { Self.has(title, $0) }
    }
    /// Whole words only, so blocking "war" doesn't hide "software".
    static func has(_ title: String, _ word: String) -> Bool {
        title.range(of: "(?<![\\p{L}\\p{N}])\(NSRegularExpression.escapedPattern(for: word))(?![\\p{L}\\p{N}])", options: [.regularExpression, .caseInsensitive]) != nil
    }
    func block(channel c: String) { let c = c.trimmingCharacters(in: .whitespaces); if !c.isEmpty, !channels.contains(c) { channels.append(c) } }
    func block(word w: String) { let w = w.trimmingCharacters(in: .whitespaces); if !w.isEmpty, !words.contains(w) { words.append(w) } }
    func allow(channel: String) { channels.removeAll { $0 == channel } }
    func allow(word: String) { words.removeAll { $0 == word } }
}

private struct EngineKey: EnvironmentKey { static let defaultValue: Engine? = nil }
extension EnvironmentValues { var engine: Engine? { get { self[EngineKey.self] } set { self[EngineKey.self] = newValue } } }
