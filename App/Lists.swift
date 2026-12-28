import SwiftUI
import WebKit

enum Look {
    static let back = Color(red: 0.055, green: 0.055, blue: 0.063)
    static let raised = Color(red: 0.12, green: 0.12, blue: 0.135)
    static let accent = Color(red: 1, green: 0.27, blue: 0.2)
}

struct WebView: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ v: WKWebView, context: Context) {}
}

/// Pictures are decoded off the main thread and kept in memory, so scrolling stays smooth.
struct Picture: View {
    let urls: [String]
    @State private var image: UIImage?
    private static let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.totalCostLimit = 90_000_000; return c }()

    var body: some View {
        Rectangle().fill(Look.raised)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) } }
            .clipped()
            .task(id: urls) {
                image = nil
                for u in urls {
                    if let hit = Self.cache.object(forKey: u as NSString) { image = hit; return }
                    guard let url = URL(string: u), let (data, r) = try? await URLSession.shared.data(from: url),
                          (r as? HTTPURLResponse)?.statusCode == 200, let raw = UIImage(data: data) else { continue }
                    // Decode no larger than the screen needs; full size would cost several MB each.
                    let fit = min(1, 1100 / max(raw.size.width, 1))
                    let ready = await raw.byPreparingThumbnail(ofSize: CGSize(width: raw.size.width * fit, height: raw.size.height * fit)) ?? raw
                    Self.cache.setObject(ready, forKey: u as NSString, cost: Int(ready.size.width * ready.size.height * 4))
                    if !Task.isCancelled { withAnimation(.easeOut(duration: 0.2)) { image = ready } }
                    return
                }
            }
    }
    static func cover(_ id: String) -> [String] { ["hq720", "hqdefault"].map { "https://i.ytimg.com/vi/\(id)/\($0).jpg" } }
}

/// Cards sink slightly under the finger, like the App Store.
struct Pressable: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View {
        c.label.scaleEffect(c.isPressed ? 0.975 : 1).opacity(c.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: c.isPressed)
    }
}

struct VideoCard: View {
    let video: Video
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picture(urls: Picture.cover(video.id))
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    if !video.length.isEmpty {
                        Text(video.length).font(.caption.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 5)).padding(8)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if video.watched > 0 {
                        GeometryReader { g in Look.accent.frame(width: g.size.width * min(video.watched, 100) / 100) }.frame(height: 3)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
            HStack(alignment: .top, spacing: 10) {
                if !video.avatar.isEmpty { Picture(urls: [video.avatar]).frame(width: 34, height: 34).clipShape(Circle()) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(video.title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                    Text([video.channel, video.info].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct VideoList: View {
    let videos: [Video]
    let play: (Video) -> Void
    var more: () -> Void = {}
    var feed: Feed?
    @ObservedObject var blocker: Blocker
    var body: some View {
        LazyVStack(spacing: 24) {
            ForEach(videos.filter { !blocker.hides(title: $0.title, channel: $0.channel) }) { v in
                Button { play(v) } label: { VideoCard(video: v) }.buttonStyle(Pressable()).videoMenu(v)
                    .onAppear { if v.id == videos.suffix(4).first?.id { more() } }
            }
            if let feed, !videos.isEmpty { MoreRow(feed: feed) } // lazy, so it only runs when you reach the end
        }
        .padding(.horizontal, 14)
    }
}

struct Notice: View {
    let title: String, detail: String
    var button: String?
    var action: () -> Void = {}
    var body: some View {
        VStack(spacing: 10) {
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let button {
                Button(button, action: action).font(.subheadline.weight(.semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 20).padding(.vertical, 11).background(.white, in: Capsule()).padding(.top, 8)
            }
        }
        .padding(32).frame(maxWidth: .infinity)
    }
}

struct HomeScreen: View {
    @ObservedObject var engine: Engine
    @ObservedObject var feed: Feed
    let account: () -> Void
    let signIn: () -> Void
    var body: some View {
        ScrollView {
            HStack {
                Text("Home").font(.largeTitle.bold())
                Spacer()
                Button(action: account) { Face(url: engine.face, size: 32).frame(width: 44, height: 44) }.accessibilityLabel("You")
            }
            .padding(.horizontal, 14)
            ContinueRow(unfinished: engine.unfinished, play: engine.play)
            VideoList(videos: feed.videos, play: engine.play, more: feed.more, feed: feed, blocker: engine.blocker)
            if feed.videos.isEmpty {
                if let p = feed.problem { Notice(title: "Couldn’t load your feed", detail: p, button: "Try again") { feed.load("/") } }
                else if engine.signedIn == false { Notice(title: "Sign in to see your feed", detail: "Your YouTube recommendations show up here.", button: "Sign in", action: signIn) }
                else if feed.loading { ProgressView().padding(.top, 120) }
                else { Notice(title: "Nothing here yet", detail: "YouTube didn’t send any videos.", button: "Try again") { feed.load("/") } }
            }
        }
        .scrollIndicators(.hidden)
        .refreshable { feed.load("/"); try? await Task.sleep(for: .seconds(1)) }
    }
}

struct ContinueRow: View {
    @ObservedObject var unfinished: Unfinished
    let play: (Video) -> Void
    var body: some View {
        if !unfinished.items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Continue watching").font(.headline).padding(.horizontal, 14)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(unfinished.items) { h in
                            Button { play(Video(id: h.id, title: h.title, channel: h.channel)) } label: { card(h) }.buttonStyle(Pressable())
                                .contextMenu { Button("Remove", systemImage: "xmark", role: .destructive) { unfinished.remove(h.id) } }
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .scrollIndicators(.hidden)
            }
            .padding(.bottom, 24)
        }
    }
    private func card(_ h: Halfway) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picture(urls: Picture.cover(h.id)).frame(width: 208, height: 117)
                .overlay(alignment: .bottomLeading) {
                    ZStack(alignment: .leading) { Color.white.opacity(0.3); Look.accent.frame(width: 208 * h.part) }.frame(height: 3)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(h.title).font(.footnote.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
            Text(h.left).font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 208, alignment: .leading).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

struct Face: View {
    let url: String, size: CGFloat
    var body: some View {
        if url.isEmpty { Image(systemName: "person.crop.circle").resizable().frame(width: size, height: size).foregroundStyle(.secondary) }
        else { Picture(urls: [url]).frame(width: size, height: size).clipShape(Circle()) }
    }
}

/// Sits under a list and asks for more whenever it is on screen.
struct MoreRow: View {
    @ObservedObject var feed: Feed
    var body: some View {
ProgressView().opacity(feed.asking ? 1 : 0).frame(maxWidth: .infinity).frame(height: 60)
            .task(id: feed.videos.count) {
                for _ in 0..<10 where !Task.isCancelled { feed.more(); try? await Task.sleep(for: .seconds(1.5)) }
            }
    }
}

struct YouScreen: View {
    @ObservedObject var engine: Engine
    @ObservedObject var feed: Feed
    let signIn: () -> Void
    @State private var leaving = false
    @State private var playlists = false
    @State private var hidden = false
    @State private var saved = false
    @State private var stats = UserDefaults.standard.bool(forKey: "stats") // set only for screenshots
    var body: some View {
        ScrollView {
            HStack(spacing: 12) {
                Face(url: engine.face, size: 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(engine.name.isEmpty ? "You" : engine.name).font(.title.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    if !engine.handle.isEmpty { Text(engine.handle).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                Menu {
                    Button("Saved", systemImage: "arrow.down.circle") { saved = true }
                    Button("Watch time", systemImage: "chart.bar.fill") { stats = true }
                    Button("Hidden videos", systemImage: "hand.raised.fill") { hidden = true }
                    if engine.signedIn == true { Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { leaving = true } }
                } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("More")
            }
            .padding(.horizontal, 14)
            if engine.signedIn == true {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        Pill(title: "Playlists") { playlists = true }
                        ForEach(Shelf.allCases) { s in
                            Button { engine.show(s) } label: {
                                Text(s.rawValue).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 36)
                                    .foregroundStyle(engine.shelf == s ? .black : .white)
                                    .background(engine.shelf == s ? .white : Look.raised, in: Capsule())
                            }
                            .accessibilityAddTraits(engine.shelf == s ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .scrollIndicators(.hidden).padding(.bottom, 10)
                VideoList(videos: feed.videos, play: engine.play, more: feed.more, feed: feed, blocker: engine.blocker)
                if feed.videos.isEmpty {
                    if let p = feed.problem { Notice(title: "Couldn’t load this", detail: p) }
                    else if feed.loading { ProgressView().padding(.top, 100) }
                    else { Notice(title: "Nothing here", detail: "YouTube has no videos in this list.") }
                }
            } else {
                Notice(title: "Sign in to YouTube", detail: "Your subscriptions, history and saved videos show up here.", button: "Sign in", action: signIn)
            }
        }
        .scrollIndicators(.hidden)
        .task(id: engine.signedIn) { if engine.signedIn == true, engine.shelf == nil { engine.show(.subscriptions) } }
        .sheet(isPresented: $playlists) { PlaylistsSheet(engine: engine) }
        .sheet(isPresented: $saved) { SavedSheet(engine: engine, saver: engine.saver) }
        .sheet(isPresented: $hidden) { HiddenSheet(blocker: engine.blocker) }
        .sheet(isPresented: $stats) { StatsSheet(stats: engine.stats) }
        .confirmationDialog("Sign out of YouTube in this app?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { engine.signOut() }
        }
    }
}

struct SearchScreen: View {
    @ObservedObject var engine: Engine
    @ObservedObject var list: Listing
    @State private var words = UserDefaults.standard.string(forKey: "search") ?? ""
    @State private var opened: PlaylistRef?
    @FocusState private var typing: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search or paste a link", text: $words).focused($typing).submitLabel(.search).autocorrectionDisabled()
                    .onSubmit { let q = words.trimmingCharacters(in: .whitespaces); if !q.isEmpty { engine.find(q) } }
                if !words.isEmpty {
                    Button { words = ""; typing = true } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 14).frame(height: 46)
            .background(Look.raised, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 14).padding(.vertical, 8)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    menu(SearchFilters.Kind.allCases, \.kind, \.name, usual: .videos)
                    if engine.filters.kind == .videos {
                        menu(SearchFilters.Length.allCases, \.length, \.name, usual: .any)
                        menu(SearchFilters.When.allCases, \.when, \.name, usual: .any)
                    }
                    Pill(title: "Most popular", on: engine.filters.popular) { engine.filters.popular.toggle() }
                }
                .padding(.horizontal, 14)
            }
            .scrollIndicators(.hidden).padding(.bottom, 8)
            ScrollView {
                ForEach(engine.filters.kind == .channels ? list.channels : []) { c in
                    Button { typing = false; engine.channelShown = c } label: {
                        HStack(spacing: 12) {
                            Picture(urls: [c.avatar]).frame(width: 52, height: 52).clipShape(Circle())
                            VStack(alignment: .leading, spacing: 2) { Text(c.name).font(.subheadline.weight(.semibold)); Text(c.facts).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 6).contentShape(Rectangle())
                    }
                    .buttonStyle(Pressable())
                }
                PlaylistRows(lists: engine.filters.kind == .playlists ? list.lists : []) { opened = $0 }
                if engine.filters.kind == .videos, !engine.searched.isEmpty { ListingView(list: list, blocker: engine.blocker, play: { typing = false; engine.play($0) }, empty: "No videos found").padding(.top, 8) }
                else if list.loading { ProgressView().padding(.top, 120) }
                else if let p = list.problem { Notice(title: "Search didn’t work", detail: p) }
            }
            .scrollIndicators(.hidden).scrollDismissesKeyboard(.immediately)
        }
        .onChange(of: engine.filters) { _, _ in if !engine.searched.isEmpty { engine.find(engine.searched) } }
        .sheet(item: $opened) { p in NavigationStack { PlaylistScreen(engine: engine, list: p) { opened = nil }.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { opened = nil } } } } }
    }
    private func menu<T: Hashable>(_ all: [T], _ key: WritableKeyPath<SearchFilters, T>, _ name: KeyPath<T, String>, usual: T) -> some View {
        let now = engine.filters[keyPath: key]
        return Menu {
            Picker("", selection: Binding(get: { now }, set: { engine.filters[keyPath: key] = $0 })) { ForEach(all, id: \.self) { Text($0[keyPath: name]).tag($0) } }
        } label: {
            HStack(spacing: 5) { Text(now[keyPath: name]); Image(systemName: "chevron.down").font(.caption2.weight(.bold)) }
                .font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 36)
                .foregroundStyle(now == usual ? .white : .black).background(now == usual ? Look.raised : .white, in: Capsule())
        }
    }
}
