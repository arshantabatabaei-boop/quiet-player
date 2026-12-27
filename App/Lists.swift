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
    private static let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 150; return c }()

    var body: some View {
        Rectangle().fill(Look.raised)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .clipped()
            .task(id: urls) {
                image = nil
                for u in urls {
                    if let hit = Self.cache.object(forKey: u as NSString) { image = hit; return }
                    guard let url = URL(string: u), let (data, r) = try? await URLSession.shared.data(from: url),
                          (r as? HTTPURLResponse)?.statusCode == 200, let raw = UIImage(data: data) else { continue }
                    let ready = await raw.byPreparingForDisplay() ?? raw
                    Self.cache.setObject(ready, forKey: u as NSString)
                    if !Task.isCancelled { image = ready }
                    return
                }
            }
    }
    static func cover(_ id: String) -> [String] { ["hq720", "hqdefault"].map { "https://i.ytimg.com/vi/\(id)/\($0).jpg" } }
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
                    Text(video.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text([video.channel, video.info].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

struct VideoList: View {
    let videos: [Video]
    let play: (Video) -> Void
    var more: () -> Void = {}
    var body: some View {
        LazyVStack(spacing: 24) {
            ForEach(videos) { v in
                VideoCard(video: v)
                    .onTapGesture { play(v) }
                    .onAppear { if v.id == videos.suffix(4).first?.id { more() } }
            }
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
    var body: some View {
        ScrollView {
            HStack {
                Text("Home").font(.largeTitle.bold())
                Spacer()
                Button(action: account) { Image(systemName: "person.crop.circle").font(.title2).frame(width: 44, height: 44) }
                    .accessibilityLabel("YouTube account")
            }
            .padding(.horizontal, 14)
            VideoList(videos: feed.videos, play: engine.play, more: feed.more)
            if feed.videos.isEmpty {
                if let p = feed.problem { Notice(title: "Couldn’t load your feed", detail: p, button: "Try again") { feed.load("/") } }
                else if engine.signedIn == false { Notice(title: "Sign in to see your feed", detail: "Your YouTube recommendations show up here.", button: "Sign in", action: account) }
                else if feed.loading { ProgressView().padding(.top, 120) }
                else { Notice(title: "Nothing here yet", detail: "YouTube didn’t send any videos.", button: "Try again") { feed.load("/") } }
            }
        }
        .scrollIndicators(.hidden)
        .refreshable { feed.load("/"); try? await Task.sleep(for: .seconds(1)) }
    }
}

struct SearchScreen: View {
    @ObservedObject var engine: Engine
    @ObservedObject var feed: Feed
    @State private var words = UserDefaults.standard.string(forKey: "search") ?? ""
    @FocusState private var typing: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search YouTube", text: $words).focused($typing).submitLabel(.search).autocorrectionDisabled()
                    .onSubmit { let q = words.trimmingCharacters(in: .whitespaces); if !q.isEmpty { engine.find(q) } }
                if !words.isEmpty {
                    Button { words = ""; typing = true } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 14).frame(height: 46)
            .background(Look.raised, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 14).padding(.vertical, 8)
            ScrollView {
                VideoList(videos: feed.videos, play: { typing = false; engine.play($0) }, more: feed.more).padding(.top, 8)
                if feed.videos.isEmpty {
                    if let p = feed.problem { Notice(title: "Search didn’t work", detail: p) }
                    else if feed.loading { ProgressView().padding(.top, 120) }
                }
            }
            .scrollIndicators(.hidden).scrollDismissesKeyboard(.immediately)
        }
    }
}
