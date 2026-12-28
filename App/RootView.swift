import SwiftUI
import MediaPlayer
import AVFoundation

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
                WebView(view: engine.library.page.web).accessibilityHidden(true)
                SavingPage(saver: engine.saver)
                Look.back
                ZStack {
                    HomeScreen(engine: engine, feed: engine.home, account: { tab = 2 }, signIn: { account = true }).opacity(tab == 0 ? 1 : 0).allowsHitTesting(tab == 0)
                    SearchScreen(engine: engine, list: engine.results).opacity(tab == 1 ? 1 : 0).allowsHitTesting(tab == 1)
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
                SavingBar(saver: engine.saver).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, bar + 8 + (engine.current != nil && engine.mini ? PlayerView.miniHeight : 0))
                    .opacity(size.width > size.height ? 0 : 1)
            }
            .frame(width: size.width, height: size.height)
            .ignoresSafeArea()
        }
        .ignoresSafeArea(.keyboard)
        .sheet(item: $engine.channelShown) { ChannelScreen(engine: engine, ref: $0) }
        .sheet(item: $engine.downloading) { DownloadSheet(saver: engine.saver, video: $0, length: engine.current?.id == $0.id ? engine.clock.duration : 0, now: engine.clock.time) }
        .modifier(SaverMessage(saver: engine.saver))
        .sheet(item: $engine.saving) { SaveSheet(engine: engine, video: $0) }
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
    @State private var settings = UserDefaults.standard.bool(forKey: "settings") // set only for screenshots
    @State private var comments = false
    @State private var chapters = false
    @State private var transcript = false
    @State private var queue = false
    @GestureState private var holding = false
    @State private var slideFrom: Double?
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
                Details(engine: engine, video: engine.current, related: engine.related, info: engine.watch, blocker: engine.blocker, openChannel: { engine.openChannel() }, openComments: { comments = true }, openChapters: { chapters = true }, openTranscript: { transcript = true }, play: engine.play) { engine.player.run("window.__more && window.__more()") }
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
                .overlay(alignment: .top) { if let t = engine.said, p == 0 { Text(t).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 8).background(.black.opacity(0.7), in: Capsule()).padding(.top, 14).transition(.opacity).allowsHitTesting(false) } }
                .animation(.easeOut(duration: 0.15), value: engine.said)
                .onTapGesture(count: 2) { at in
                    if engine.mini { settle(mini: false); return }
                    let back = at.x < full.width / 2
                    engine.seek(engine.clock.time + (back ? -10 : 10)); engine.say(back ? "− 10 seconds" : "+ 10 seconds")
                    UISelectionFeedbackGenerator().selectionChanged()
                }
                .onTapGesture { if engine.mini { settle(mini: false) } else { show(!controls) } }
                .gesture(swipe(travel, wide: wide))
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).sequenced(before: DragGesture(minimumDistance: 0)).updating($holding) { v, on, _ in if case .second(true, _) = v { on = true } })
                .scaleEffect(scale, anchor: .topLeading)
                .offset(y: y)
        }
        .offset(y: engine.current == nil ? size.height : 0)
        .animation(.spring(response: 0.38, dampingFraction: 0.88), value: engine.current == nil)
        .statusBarHidden(wide && engine.current != nil && !engine.mini)
        .persistentSystemOverlays(wide && engine.current != nil && !engine.mini ? .hidden : .automatic)
        .onChange(of: wide, initial: true) { _, now in engine.wide = now; engine.applyFit() }
        .onChange(of: engine.current?.id) { _, _ in show(true) }
        .onChange(of: engine.watch.comments) { _, t in if !t.isEmpty, UserDefaults.standard.bool(forKey: "comments") { comments = true } } // only for screenshots
        .sheet(isPresented: $settings) { SettingsSheet(engine: engine) }
        .sheet(isPresented: $comments) { CommentsSheet(tube: engine.tube, token: engine.watch.comments) }
        .sheet(isPresented: $chapters) { ChaptersSheet(chapters: engine.watch.chapters, go: { engine.seek($0); chapters = false }, clock: engine.clock) }
        .sheet(isPresented: $transcript) { TranscriptSheet(engine: engine, id: engine.current?.id ?? "") { engine.seek($0); transcript = false } }
        .sheet(isPresented: $queue) { QueueSheet(engine: engine) }
        .onChange(of: holding) { _, on in if !engine.mini { if on { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }; engine.rush(on) } }
    }

    private func swipe(_ travel: CGFloat, wide: Bool) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { v in
                if !wide || engine.mini { drag = v.translation.height; return }
                // Sideways: brightness on the left, volume on the right, the middle leaves full screen.
                let x = v.startLocation.x / size.width
                guard x < 0.33 || x > 0.67, !holding, slideFrom != nil || abs(v.translation.height) > abs(v.translation.width) else { return }
                let left = x < 0.33, from = slideFrom ?? (left ? Double(UIScreen.main.brightness) : SystemVolume.level)
                slideFrom = from
                let to = min(1, max(0, from - Double(v.translation.height / size.height) * 1.3))
                if left { UIScreen.main.brightness = to } else { SystemVolume.level = to }
                engine.say("\(left ? "Brightness" : "Volume") \(Int((to * 100).rounded()))%")
            }
            .onEnded { v in
                if slideFrom != nil { slideFrom = nil; return }
                if wide, !engine.mini { if v.translation.height > 60 { engine.turn(false) }; return }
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
        } else if engine.limitHit {
            Notice(title: "That’s your limit for today", detail: "You set \(Stats.text(Double(engine.stats.limit) * 60)) a day.", button: "Keep watching today") { engine.keepWatching() }.background(.black)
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
                        if engine.watch.chapters.count > 1 { ChapterLabel(chapters: engine.watch.chapters, clock: engine.clock) { chapters = true } }
                        Spacer()
                        if !engine.queue.isEmpty {
                            icon("forward.end.fill", 18, "Play next") { engine.playNext() }
                            icon("list.bullet", 18, "Up next") { queue = true }
                        }
                        icon("gearshape.fill", 18, "Quality and speed") { settings = true }
                        if wide { icon(engine.fill ? "rectangle.arrowtriangle.2.inward" : "rectangle.arrowtriangle.2.outward", 18, engine.fill ? "Show whole picture" : "Fill screen") { engine.toggleFill() } }
                        icon("pip.enter", 18, "Picture in picture") { engine.pictureInPicture() }
                    }
                    Spacer()
                    HStack(spacing: 0) {
                        TimeSlider(clock: engine.clock, scrub: $scrub) { engine.seek($0); show(true) }.frame(maxWidth: .infinity)
                        icon(wide ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", 15, wide ? "Leave full screen" : "Full screen") { engine.turn(!wide) }
                    }
                }
                .padding(.horizontal, wide ? max(insets.leading, insets.trailing) : 0).padding(.bottom, wide ? insets.bottom : 0)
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
    let engine: Engine
    let video: Video?, related: [Video], info: WatchInfo
    @ObservedObject var blocker: Blocker
    let openChannel: () -> Void, openComments: () -> Void, openChapters: () -> Void, openTranscript: () -> Void
    let play: (Video) -> Void, more: () -> Void
    static func == (a: Details, b: Details) -> Bool { a.video == b.video && a.related == b.related && a.info == b.info }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                Text(video?.title ?? "").font(.title3.bold())
                About(info: info)
                ActionRow(engine: engine, openChannel: openChannel)
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        if let video { Pill(title: "Download") { engine.downloading = video } }
                        if !info.comments.isEmpty { Pill(title: "Comments", act: openComments) }
                        if info.chapters.count > 1 { Pill(title: "Chapters", act: openChapters) }
                        if !info.transcript.isEmpty { Pill(title: "Transcript", act: openTranscript) }
                        if engine.signedIn == true, let video { Pill(title: "Save to playlist") { engine.saving = video } }
                        if let video, let u = URL(string: "https://youtu.be/\(video.id)") {
                            ShareLink(item: u) { Text("Share").font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 36).background(Look.raised, in: Capsule()) }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            VideoList(videos: related, play: play, more: more, blocker: blocker)
        }
        .id(video?.id) // a new video starts at the top
        .scrollIndicators(.hidden)
    }
}

/// Views and date, with the description behind a tap.
struct About: View {
    let info: WatchInfo
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Text([info.views, info.date].filter { !$0.isEmpty }.joined(separator: " · "))
                    if !info.about.isEmpty { Text(open ? "less" : "more").fontWeight(.semibold).foregroundStyle(.white) }
                }
                .font(.footnote).foregroundStyle(.secondary).frame(minHeight: 24)
            }
            .disabled(info.about.isEmpty)
            if open { Text(info.about).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled) }
        }
    }
}

struct ChapterLabel: View {
    let chapters: [Chapter]
    @ObservedObject var clock: Clock
    let open: () -> Void
    var body: some View {
        if let c = chapters.last(where: { $0.time <= clock.time }) {
            Button(action: open) { Text(c.title).font(.footnote.weight(.semibold)).lineLimit(1).frame(maxWidth: 170, alignment: .leading).frame(height: 48) }.accessibilityLabel("Chapter: \(c.title)")
        }
    }
}

/// iOS only lets an app change the volume through its own slider, so one sits off screen.
@MainActor
enum SystemVolume {
    private static let view: MPVolumeView = {
        let v = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 100, height: 40))
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.addSubview(v)
        return v
    }()
    static var level: Double {
        get { _ = view; return Double(AVAudioSession.sharedInstance().outputVolume) }
        set { view.subviews.compactMap { $0 as? UISlider }.first?.value = Float(newValue) }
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

struct ActionRow: View {
    @ObservedObject var engine: Engine
    let openChannel: () -> Void
    @State private var leaving = false
    var body: some View {
        HStack(spacing: 6) {
            Button(action: openChannel) {
                HStack(spacing: 4) {
                    Text(engine.current?.channel ?? "").lineLimit(1)
                    if engine.current?.channelId.isEmpty == false { Image(systemName: "chevron.right").font(.caption2.weight(.bold)) }
                }
                .font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 44)
            }
            .disabled(engine.current?.channelId.isEmpty != false)
            Spacer(minLength: 8)
            if engine.signedIn == true, engine.actions.ready {
                let a = engine.actions
                Button { engine.press("like") } label: {
                    HStack(spacing: 5) { Image(systemName: a.liked ? "hand.thumbsup.fill" : "hand.thumbsup"); Text(a.likes).font(.footnote) }.frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Like").accessibilityAddTraits(a.liked ? .isSelected : [])
                Button { engine.press("dislike") } label: {
                    HStack(spacing: 5) {
                        Image(systemName: a.disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                        if let n = engine.dislikes { Text(n.formatted(.number.notation(.compactName))).font(.footnote) }
                    }
                    .frame(minWidth: 40, minHeight: 44)
                }
                    .accessibilityLabel(engine.dislikes.map { "Dislike, about \($0)" } ?? "Dislike").accessibilityAddTraits(a.disliked ? .isSelected : [])
                Button { if a.subscribed { leaving = true } else { subscribe(true) } } label: {
                    Text(a.subscribed ? "Subscribed" : "Subscribe").font(.footnote.weight(.semibold)).padding(.horizontal, 13).frame(height: 32)
                        .foregroundStyle(a.subscribed ? .white : .black).background(a.subscribed ? Look.raised : .white, in: Capsule())
                }
            }
        }
        .sensoryFeedback(.selection, trigger: engine.actions.liked)
        .confirmationDialog("Unsubscribe from \(engine.current?.channel ?? "this channel")?", isPresented: $leaving, titleVisibility: .visible) { Button("Unsubscribe", role: .destructive) { subscribe(false) } }
    }
    private func subscribe(_ on: Bool) {
        guard let id = engine.current?.channelId, !id.isEmpty else { return }
        engine.actions.subscribed = on
        Task { if !(await engine.subscribe(id, on)), engine.current?.channelId == id { engine.actions.subscribed = !on } }
    }
}

struct SettingsSheet: View {
    @ObservedObject var engine: Engine
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Best available", engine.quality == "best") { engine.setQuality("best") }
                    ForEach(engine.qualities) { q in row(q.label, engine.quality == q.id) { engine.setQuality(q.id) } }
                    row("Auto", engine.quality == "auto") { engine.setQuality("auto") }
                } header: { Text("Quality") } footer: {
                    Text(engine.height > 0 ? "Now playing in \(engine.height)p. Higher quality uses more battery and data." : "Higher quality uses more battery and data.")
                }
                Section { Toggle("Captions", isOn: Binding(get: { engine.captions }, set: { engine.setCaptions($0) })).tint(Look.accent) }
                Section { Toggle("Skip sponsors", isOn: $engine.skipSponsors).tint(Look.accent) } footer: { Text("Jumps over paid promotions that other viewers have marked.") }
                Section {
                    Picker("Sleep timer", selection: Binding(get: { engine.sleep }, set: { engine.setSleep($0) })) {
                        Text("Off").tag(0); Text("15 min").tag(15); Text("30 min").tag(30); Text("60 min").tag(60); Text("End of video").tag(-1)
                    }
                }
                Section("Speed") {
                    Picker("Speed", selection: Binding(get: { engine.speed }, set: { engine.setSpeed($0) })) {
                        ForEach([0.75, 1, 1.25, 1.5, 2], id: \.self) { Text($0 == 1 ? "Normal" : "\($0.formatted())×").tag($0) }
                    }
                    .pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                Section {
                    slide("Volume", \.boost, 1...3, 0.25) { "\(Int(($0 * 100).rounded()))%" }
                    slide("Bass", \.bass, -12...12, 1, decibels)
                    slide("Middle", \.mid, -12...12, 1, decibels)
                    slide("Treble", \.treble, -12...12, 1, decibels)
                    if !engine.sound.flat { Button("Back to normal") { engine.resetSound() }.foregroundStyle(Look.accent) }
                } header: { Text("Sound") } footer: {
                    Text("If the sound stops when you lock the phone, tap Back to normal.")
                }
            }
            .navigationTitle("Playback").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
    private func decibels(_ v: Double) -> String { v == 0 ? "0" : String(format: "%+.0f dB", v) }
    private func slide(_ t: String, _ key: WritableKeyPath<Sound, Double>, _ range: ClosedRange<Double>, _ step: Double, _ show: @escaping (Double) -> String) -> some View {
        HStack(spacing: 12) {
            Text(t).frame(width: 62, alignment: .leading)
            Slider(value: Binding(get: { engine.sound[keyPath: key] }, set: { var s = engine.sound; s[keyPath: key] = $0; engine.setSound(s) }), in: range, step: step)
                .tint(Look.accent).accessibilityLabel(t).accessibilityValue(show(engine.sound[keyPath: key]))
            Text(show(engine.sound[keyPath: key])).font(.footnote.monospacedDigit()).foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
        }
    }
    private func row(_ t: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { HStack { Text(t); Spacer(); if on { Image(systemName: "checkmark").fontWeight(.semibold) } }.contentShape(Rectangle()) }
            .foregroundStyle(.white).accessibilityAddTraits(on ? .isSelected : [])
    }
}
