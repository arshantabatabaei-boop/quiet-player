import SwiftUI

struct RootView: View {
    @ObservedObject var engine: Engine
    @State private var tab = UserDefaults.standard.string(forKey: "search") == nil ? UserDefaults.standard.integer(forKey: "tab") : 1
    @State private var account = false

    var body: some View {
        GeometryReader { g in
            let i = g.safeAreaInsets
            let size = CGSize(width: g.size.width + i.leading + i.trailing, height: g.size.height + i.top + i.bottom)
            let bar = 50 + i.bottom
            ZStack(alignment: .topLeading) {
                WebView(view: engine.home.page.web).accessibilityHidden(true)
                WebView(view: engine.search.page.web).accessibilityHidden(true)
                WebView(view: engine.library.page.web).accessibilityHidden(true)
                Look.back
                ZStack {
                    HomeScreen(engine: engine, feed: engine.home, account: { tab = 2 }, signIn: { account = true }).opacity(tab == 0 ? 1 : 0).allowsHitTesting(tab == 0)
                    SearchScreen(engine: engine, feed: engine.search).opacity(tab == 1 ? 1 : 0).allowsHitTesting(tab == 1)
                    if tab == 2 { YouScreen(engine: engine, feed: engine.library) { account = true } }
                }
                .padding(.top, i.top)
                .padding(.bottom, bar + (engine.current == nil ? 0 : PlayerView.miniHeight))
                HStack {
                    item(0, "house.fill", "Home")
                    item(1, "magnifyingglass", "Search")
                    item(2, "person.crop.circle", "You")
                }
                .frame(height: 50).padding(.bottom, i.bottom).background(Look.back)
                .frame(maxHeight: .infinity, alignment: .bottom)
                PlayerView(engine: engine, size: size, insets: i, bar: bar)
            }
            .frame(width: size.width, height: size.height)
            .ignoresSafeArea()
        }
        .ignoresSafeArea(.keyboard)
        .sheet(isPresented: $account, onDismiss: { engine.home.load("/") }) { AccountSheet() }
    }

    private func item(_ n: Int, _ icon: String, _ name: String) -> some View {
        Button { tab = n; UISelectionFeedbackGenerator().selectionChanged() } label: {
            VStack(spacing: 3) { Image(systemName: icon).font(.system(size: 19)); Text(name).font(.caption2) }
                .foregroundStyle(tab == n ? .white : .secondary).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }
        .accessibilityAddTraits(tab == n ? .isSelected : [])
    }
}

struct AccountSheet: View {
    @State private var page = Page(role: "account")
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            WebView(view: page.web).ignoresSafeArea(edges: .bottom)
                .navigationTitle("Sign in").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { dismiss() } } }
        }
        .onAppear {
            guard page.web.url == nil else { return }
            page.onMessage = { if $0["signedIn"] as? Bool == true { dismiss() } } // closes by itself once signed in
            var u = URLComponents(string: "https://accounts.google.com/ServiceLogin")!
            u.queryItems = [URLQueryItem(name: "service", value: "youtube"), URLQueryItem(name: "continue", value: "https://m.youtube.com/signin?action_handle_signin=true&app=m&next=%2F")]
            page.web.load(URLRequest(url: u.url!))
        }
    }
}

struct PlayerView: View {
    static let miniHeight: CGFloat = 64
    @ObservedObject var engine: Engine
    let size: CGSize, insets: EdgeInsets, bar: CGFloat
    @State private var drag: CGFloat = 0
    @State private var controls = true
    @State private var scrub: Double?
    @State private var hide: Task<Void, Never>?

    var body: some View {
        let wide = size.width > size.height
        let full = wide ? size : CGSize(width: size.width, height: size.width * 9 / 16)
        let travel = size.height - bar - Self.miniHeight - insets.top
        // 0 is open, 1 is the mini player.
        let p = wide && !engine.mini ? 0 : min(max((engine.mini ? 1 : 0) + drag / travel, 0), 1)
        let scale = 1 - p * (1 - Self.miniHeight / full.height)
        let y = (wide ? 0 : insets.top) + p * (size.height - bar - Self.miniHeight - (wide ? 0 : insets.top))
        ZStack(alignment: .topLeading) {
            (wide ? Color.black : Look.back).opacity(p < 1 ? Double(1 - p) : 0).allowsHitTesting(p < 0.5)
            if !wide {
                Details(video: engine.current, related: engine.related, play: engine.play) { engine.player.run("window.__more && window.__more()") }
                    .equatable().padding(.bottom, insets.bottom)
                    .frame(width: size.width, height: max(0, size.height - insets.top - full.height))
                    .offset(y: y + full.height * scale).opacity(Double(max(0, 1 - p * 2.5))).allowsHitTesting(p == 0)
            }
            miniBar(videoWidth: full.width * scale).frame(width: size.width, height: Self.miniHeight)
                .background(Look.raised).offset(y: y).opacity(Double(max(0, p * 3 - 2))).allowsHitTesting(p == 1)
            WebView(view: engine.player.web)
                .frame(width: full.width, height: full.height).background(.black)
                .overlay { if p == 0 { overlay(wide: wide) } }
                .contentShape(Rectangle())
                .onTapGesture { if engine.mini { settle(mini: false) } else { show(!controls) } }
                .gesture(wide && !engine.mini ? nil : swipe(travel))
                .scaleEffect(scale, anchor: .topLeading)
                .offset(y: y)
        }
        .offset(y: engine.current == nil ? size.height : 0)
        .animation(.spring(response: 0.38, dampingFraction: 0.88), value: engine.current == nil)
        .statusBarHidden(wide && engine.current != nil && !engine.mini)
        .onChange(of: engine.current?.id) { _, _ in show(true) }
    }

    private func swipe(_ travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { drag = $0.translation.height }
            .onEnded { v in
                let end = (engine.mini ? 1 : 0) + v.predictedEndTranslation.height / travel
                settle(mini: end > 0.4)
            }
    }
    private func settle(mini: Bool) {
        if mini != engine.mini { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) { engine.mini = mini; drag = 0 }
    }
    private func show(_ on: Bool) {
        hide?.cancel()
        withAnimation(.easeOut(duration: 0.18)) { controls = on }
        guard on else { return }
        hide = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled, scrub == nil, engine.playing { withAnimation(.easeOut(duration: 0.25)) { controls = false } }
        }
    }

    @ViewBuilder private func overlay(wide: Bool) -> some View {
        if let b = engine.blocked {
            Notice(title: "Can’t play this", detail: b).background(.black)
        } else if controls {
            ZStack {
                Color.black.opacity(0.45)
                HStack(spacing: 44) {
                    icon("gobackward.10", 26, "Back 10 seconds") { engine.seek(engine.clock.time - 10) }
                    icon(engine.playing ? "pause.fill" : "play.fill", 38, engine.playing ? "Pause" : "Play") { engine.toggle() }
                    icon("goforward.10", 26, "Forward 10 seconds") { engine.seek(engine.clock.time + 10) }
                }
                VStack {
                    HStack {
                        if !wide { icon("chevron.down", 18, "Minimise") { settle(mini: true) } }
                        Spacer()
                        icon("pip.enter", 18, "Picture in picture") { engine.pictureInPicture() }
                    }
                    Spacer()
                    TimeSlider(clock: engine.clock, scrub: $scrub) { engine.seek($0); show(true) }
                }
                .padding(.horizontal, wide ? insets.leading : 0).padding(.bottom, wide ? insets.bottom : 0)
            }
            .transition(.opacity)
        }
    }
    private func icon(_ name: String, _ s: CGFloat, _ label: String, _ act: @escaping () -> Void) -> some View {
        Button { act(); show(true) } label: { Image(systemName: name).font(.system(size: s, weight: .semibold)).frame(width: 48, height: 48).contentShape(Rectangle()) }
            .accessibilityLabel(label)
    }
    private func miniBar(videoWidth: CGFloat) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(engine.current?.title ?? "").font(.footnote.weight(.semibold)).lineLimit(1)
                Text(engine.current?.channel ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).onTapGesture { settle(mini: false) }
            Button { engine.toggle() } label: { Image(systemName: engine.playing ? "pause.fill" : "play.fill").frame(width: 44, height: 44) }.accessibilityLabel(engine.playing ? "Pause" : "Play")
            Button { engine.close() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }.accessibilityLabel("Close")
        }
        .padding(.leading, videoWidth + 10).padding(.trailing, 6)
    }
}

/// Redraws only when the video or suggestions change, not while the player is dragged.
struct Details: View, Equatable {
    let video: Video?, related: [Video]
    let play: (Video) -> Void, more: () -> Void
    static func == (a: Details, b: Details) -> Bool { a.video == b.video && a.related == b.related }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                Text(video?.title ?? "").font(.title3.bold())
                Text(video?.channel ?? "").font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            VideoList(videos: related, play: play, more: more)
        }
        .id(video?.id) // a new video starts at the top
        .scrollIndicators(.hidden)
    }
}

struct TimeSlider: View {
    @ObservedObject var clock: Clock
    @Binding var scrub: Double?
    let seek: (Double) -> Void
    var body: some View {
        if clock.duration > 0 {
            HStack(spacing: 10) {
                Text(label(scrub ?? clock.time))
                Slider(value: Binding(get: { scrub ?? min(clock.time, clock.duration) }, set: { scrub = $0 }), in: 0...clock.duration) { editing in
                    if !editing, let s = scrub { scrub = nil; seek(s) }
                }
                .tint(Look.accent).accessibilityLabel("Position")
                Text(label(clock.duration))
            }
            .font(.caption.monospacedDigit()).padding(.horizontal, 12).padding(.bottom, 4)
        }
    }
    private func label(_ s: Double) -> String {
        let n = Int(s)
        return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
    }
}
