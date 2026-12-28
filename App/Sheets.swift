import SwiftUI

/// Title and Done button shared by every sheet.
private struct Titled: ViewModifier {
    let title: String
    @Environment(\.dismiss) private var dismiss
    func body(content: Content) -> some View {
        NavigationStack {
            content.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
extension View { func sheetTitle(_ t: String) -> some View { modifier(Titled(title: t)) } }

struct Pill: View {
    let title: String; var on = false; let act: () -> Void
    var body: some View {
        Button(action: act) {
            Text(title).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(height: 36)
                .foregroundStyle(on ? .black : .white).background(on ? .white : Look.raised, in: Capsule())
        }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct ListingView: View {
    @ObservedObject var list: Listing
    @ObservedObject var blocker: Blocker
    let play: (Video) -> Void
    var empty = "Nothing here"
    var body: some View {
        let shown = list.videos.filter { !blocker.hides(title: $0.title, channel: $0.channel) }
        LazyVStack(spacing: 24) {
            ForEach(shown) { v in
                Button { play(v) } label: { VideoCard(video: v) }.buttonStyle(Pressable()).videoMenu(v)
            }
            if !list.videos.isEmpty {
                ProgressView().opacity(list.loading ? 1 : 0).frame(maxWidth: .infinity).frame(height: 60)
                    .onAppear { list.more() }.id(list.videos.count) // a new row each time, so it asks again
            }
        }
        .padding(.horizontal, 14)
        if list.videos.isEmpty, list.lists.isEmpty {
            if let p = list.problem { Notice(title: "Couldn’t load this", detail: p) }
            else if list.loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 100) }
            else { Notice(title: empty, detail: "") }
        }
    }
}

/// Hold a video for these.
private struct VideoMenu: ViewModifier {
    let video: Video
    @Environment(\.engine) private var engine
    func body(content: Content) -> some View {
        content.contextMenu {
            if let engine {
                Button("Play next", systemImage: "text.insert") { engine.enqueue(video, first: true) }
                Button("Add to queue", systemImage: "text.append") { engine.enqueue(video, first: false) }
                Button("Download", systemImage: "arrow.down.circle") { engine.downloading = video }
                if engine.signedIn == true { Button("Save to playlist", systemImage: "plus.rectangle.on.folder") { engine.saving = video } }
                if !video.channelId.isEmpty { Button("Open channel", systemImage: "person.crop.square") { engine.openChannel(video) } }
                if let u = URL(string: "https://youtu.be/\(video.id)") { ShareLink(item: u) }
                if !video.channel.isEmpty { Button("Hide \(video.channel)", systemImage: "hand.raised", role: .destructive) { engine.blocker.block(channel: video.channel) } }
            }
        }
    }
}
extension View { func videoMenu(_ v: Video) -> some View { modifier(VideoMenu(video: v)) } }

// MARK: Comments

@MainActor
final class Comments: ObservableObject {
    @Published var items: [Comment] = []
    @Published var replies: [String: [Comment]] = [:]
    @Published var replyNext: [String: String] = [:]
    @Published var count = ""
    @Published var sorts: [Choice] = []
    @Published var create = ""
    @Published var loading = false
    @Published var problem: String?
    private var next = ""
    let tube: Tube
    init(_ tube: Tube) { self.tube = tube }

    func open(_ token: String) async {
        guard !token.isEmpty else { problem = "Comments are turned off for this video."; return }
        loading = true; problem = nil; items = []; replies = [:]; replyNext = [:]
        defer { loading = false }
        do {
            let p: CommentPage = try await tube.ask("comments", ["token": token])
            items = p.items; next = p.next
            if let c = p.count { count = c }
            if let c = p.create { create = c }
            if let s = p.sorts, !s.isEmpty { sorts = s }
        } catch { problem = error.localizedDescription }
    }
    func more() async {
        guard !loading, !next.isEmpty else { return }
        loading = true; defer { loading = false }
        guard let p: CommentPage = try? await tube.ask("comments", ["token": next]) else { return }
        let have = Set(items.map(\.id)); items += p.items.filter { !have.contains($0.id) }; next = p.next
    }
    func showReplies(_ c: Comment) async {
        let token = replyNext[c.id] ?? c.more
        guard !token.isEmpty, let p: CommentPage = try? await tube.ask("comments", ["token": token]) else { return }
        let have = Set((replies[c.id] ?? []).map(\.id))
        replies[c.id, default: []] += p.items.filter { !have.contains($0.id) }
        replyNext[c.id] = p.next
    }
    func like(_ c: Comment, under parent: String?) async {
        let action = c.liked ? c.unlike : c.like
        guard !action.isEmpty else { problem = "Sign in to like comments."; return }
        set(c.id, parent, !c.liked)
        do { try await tube.run("act", ["action": action]) } catch { set(c.id, parent, c.liked); problem = error.localizedDescription }
    }
    private func set(_ id: String, _ parent: String?, _ liked: Bool) {
        if let parent { if let i = replies[parent]?.firstIndex(where: { $0.id == id }) { replies[parent]?[i].liked = liked } }
        else if let i = items.firstIndex(where: { $0.id == id }) { items[i].liked = liked }
    }
    /// Returns false when it did not go through, so the text stays in the box.
    func send(_ text: String, to parent: Comment?) async -> Bool {
        struct Sent: Decodable { let item: Comment? }
        do {
            let s: Sent = try await tube.ask(parent == nil ? "comment" : "reply", ["params": parent?.reply ?? create, "text": text])
            if let new = s.item { if let parent { replies[parent.id, default: []].append(new) } else { items.insert(new, at: 0) } }
            return true
        } catch { problem = error.localizedDescription; return false }
    }
}

struct CommentsSheet: View {
    @StateObject private var model: Comments
    let token: String
    @State private var text = ""
    @State private var answering: Comment?
    @State private var sending = false
    @FocusState private var typing: Bool
    init(tube: Tube, token: String) { _model = StateObject(wrappedValue: Comments(tube)); self.token = token }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if model.sorts.count > 1 {
                    HStack(spacing: 8) { ForEach(model.sorts) { s in Pill(title: s.title, on: s.on) { Task { await model.open(s.token) } } } }
                }
                ForEach(model.items) { c in
                    VStack(alignment: .leading, spacing: 14) {
                        row(c, under: nil)
                        ForEach(model.replies[c.id] ?? []) { r in row(r, under: c.id).padding(.leading, 44) }
                        if !(model.replyNext[c.id] ?? c.more).isEmpty {
                            Button(model.replies[c.id] == nil ? "\(c.replies.isEmpty ? "Show" : c.replies) replies" : "More replies") { Task { await model.showReplies(c) } }
                                .font(.footnote.weight(.semibold)).foregroundStyle(Look.accent).frame(minHeight: 32).padding(.leading, 44)
                        }
                    }
                }
                if !model.items.isEmpty { ProgressView().opacity(model.loading ? 1 : 0).frame(maxWidth: .infinity).frame(height: 50).onAppear { Task { await model.more() } }.id(model.items.count) }
            }
            .padding(14)
            if model.items.isEmpty {
                if model.loading { ProgressView().padding(.top, 80) } else { Notice(title: "No comments", detail: model.problem ?? "Nobody has written anything yet.") }
            }
        }
        .scrollDismissesKeyboard(.interactively).background(Look.back)
        .safeAreaInset(edge: .bottom) { if !model.create.isEmpty { box } }
        .sheetTitle(model.count.isEmpty ? "Comments" : "Comments \(model.count)")
        .presentationDetents([.fraction(0.65), .large])
        .task { if model.items.isEmpty { await model.open(token) } }
        .alert(model.problem ?? "", isPresented: Binding(get: { model.problem != nil && !model.items.isEmpty }, set: { if !$0 { model.problem = nil } })) { Button("OK") {} }
    }
    private func row(_ c: Comment, under parent: String?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Picture(urls: [c.avatar]).frame(width: parent == nil ? 34 : 26, height: parent == nil ? 34 : 26).clipShape(Circle())
            VStack(alignment: .leading, spacing: 4) {
                if c.pinned { Label("Pinned", systemImage: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
                HStack(spacing: 6) {
                    Text(c.author).font(.caption.weight(.semibold)).foregroundStyle(c.creator ? Look.accent : .secondary).lineLimit(1)
                    Text(c.when).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(c.text).font(.subheadline).textSelection(.enabled)
                HStack(spacing: 18) {
                    Button { Task { await model.like(c, under: parent) } } label: {
                        HStack(spacing: 5) { Image(systemName: c.liked ? "hand.thumbsup.fill" : "hand.thumbsup"); Text(c.likes) }.frame(minHeight: 36)
                    }
                    .accessibilityLabel("Like, \(c.likes)")
                    if !c.reply.isEmpty { Button("Reply") { answering = c; typing = true }.frame(minHeight: 36) }
                    if c.hearted { Image(systemName: "heart.fill").foregroundStyle(Look.accent).accessibilityLabel("Liked by the channel") }
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
    private var box: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let a = answering {
                HStack { Text("Replying to \(a.author)").font(.caption).foregroundStyle(.secondary); Spacer(); Button("Cancel") { answering = nil }.font(.caption) }
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Add a comment", text: $text, axis: .vertical).lineLimit(1...5).focused($typing)
                    .padding(.horizontal, 14).padding(.vertical, 10).background(Look.raised, in: RoundedRectangle(cornerRadius: 20))
                Button {
                    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    sending = true
                    Task { if await model.send(t, to: answering) { text = ""; answering = nil; typing = false }; sending = false }
                } label: { Image(systemName: "arrow.up").font(.body.weight(.bold)).foregroundStyle(.black).frame(width: 40, height: 40).background(.white, in: Circle()) }
                    .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).opacity(text.isEmpty || sending ? 0.4 : 1).accessibilityLabel("Send")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8).background(Look.back)
    }
}

// MARK: Channel

struct ChannelScreen: View {
    @ObservedObject var engine: Engine
    let ref: ChannelRef
    @StateObject private var list: Listing
    @State private var info: ChannelInfo?
    @State private var tab = ""
    @State private var problem: String?
    @State private var leaving = false
    @State private var opened: PlaylistRef?
    init(engine: Engine, ref: ChannelRef) { self.engine = engine; self.ref = ref; _list = StateObject(wrappedValue: Listing(engine.tube)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let i = info {
                    if !i.banner.isEmpty { Picture(urls: [i.banner]).aspectRatio(6.2, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 12)) }
                    HStack(spacing: 12) {
                        Picture(urls: [i.avatar]).frame(width: 64, height: 64).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(i.name).font(.title3.bold()).lineLimit(2)
                            Text([i.handle, i.facts].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    if !i.about.isEmpty { Text(i.about).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
                    if engine.signedIn == true {
                        Button { if i.subscribed { leaving = true } else { set(true) } } label: {
                            Text(i.subscribed ? "Subscribed" : "Subscribe").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 40)
                                .foregroundStyle(i.subscribed ? .white : .black).background(i.subscribed ? Look.raised : .white, in: Capsule())
                        }
                    }
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(i.tabs, id: \.title) { t in Pill(title: t.title, on: tab == t.title) { show(t) } }
                            if list.sorts.count > 1 {
                                Menu {
                                    ForEach(list.sorts) { s in Button { list.sort(s) } label: { if s.on { Label(s.title, systemImage: "checkmark") } else { Text(s.title) } } }
                                } label: {
                                    Label(list.sorts.first(where: \.on)?.title ?? "Sort", systemImage: "arrow.up.arrow.down").font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 14).frame(height: 36).background(Look.raised, in: Capsule())
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
            .padding(14)
            if let problem, info == nil { Notice(title: "Couldn’t open this channel", detail: problem) }
            else if info == nil { ProgressView().padding(.top, 80) }
            else {
                PlaylistRows(lists: list.lists) { opened = $0 }
                ListingView(list: list, blocker: engine.blocker, play: { engine.play($0); engine.channelShown = nil })
            }
        }
        .background(Look.back).scrollIndicators(.hidden)
        .navigationDestination(item: $opened) { PlaylistScreen(engine: engine, list: $0) { engine.channelShown = nil } }
        .sheetTitle(info?.name ?? ref.name)
        .task {
            guard info == nil else { return }
            do {
                let i: ChannelInfo = try await engine.tube.ask("channel", ["id": ref.id])
                info = i; list.by = ChannelRef(id: i.id, name: i.name, avatar: i.avatar)
                if let t = i.tabs.first { show(t) }
            } catch { problem = error.localizedDescription }
        }
        .confirmationDialog("Unsubscribe from \(info?.name ?? "this channel")?", isPresented: $leaving, titleVisibility: .visible) { Button("Unsubscribe", role: .destructive) { set(false) } }
    }
    private func show(_ t: ChannelInfo.Tab) { tab = t.title; list.open("tab", ["id": info?.id ?? ref.id, "params": t.params]) }
    private func set(_ on: Bool) {
        guard let id = info?.id else { return }
        info?.subscribed = on
        Task { if !(await engine.subscribe(id, on)) { info?.subscribed = !on } }
    }
}

// MARK: Playlists

struct PlaylistRows: View {
    let lists: [PlaylistRef]; let open: (PlaylistRef) -> Void
    var body: some View {
        LazyVStack(spacing: 14) {
            ForEach(lists) { p in
                Button { open(p) } label: {
                    HStack(spacing: 12) {
                        Picture(urls: [p.picture]).frame(width: 120, height: 68).clipShape(RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(p.title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                            if !p.count.isEmpty { Text(p.count).font(.footnote).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(Pressable())
            }
        }
        .padding(.horizontal, 14)
    }
}

struct PlaylistScreen: View {
    @ObservedObject var engine: Engine
    let list: PlaylistRef, done: () -> Void
    @StateObject private var videos: Listing
    init(engine: Engine, list: PlaylistRef, done: @escaping () -> Void) { self.engine = engine; self.list = list; self.done = done; _videos = StateObject(wrappedValue: Listing(engine.tube)) }
    var body: some View {
        ScrollView {
            if videos.videos.count > 1 {
                Button { engine.playAll(videos.videos); done() } label: {
                    Label("Play all", systemImage: "play.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 42).background(.white, in: Capsule())
                }
                .padding(14)
            }
            ListingView(list: videos, blocker: engine.blocker, play: { engine.play($0); done() }, empty: "This playlist is empty")
        }
        .background(Look.back).scrollIndicators(.hidden).navigationTitle(list.title).navigationBarTitleDisplayMode(.inline)
        .onAppear { if videos.videos.isEmpty { videos.open("list", ["id": list.id]) } }
    }
}

struct PlaylistsSheet: View {
    @ObservedObject var engine: Engine
    @State private var lists: [PlaylistRef]?
    @State private var problem: String?
    @State private var opened: PlaylistRef?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ScrollView {
            if let lists { PlaylistRows(lists: lists) { opened = $0 }.padding(.top, 14); if lists.isEmpty { Notice(title: "No playlists yet", detail: "Hold any video and tap Save to playlist.") } }
            else if let problem { Notice(title: "Couldn’t load your playlists", detail: problem) } else { ProgressView().padding(.top, 80) }
        }
        .background(Look.back)
        .navigationDestination(item: $opened) { PlaylistScreen(engine: engine, list: $0) { dismiss() } }
        .sheetTitle("Playlists")
        .task { do { let p: Lists = try await engine.tube.ask("lists"); lists = p.lists } catch { problem = error.localizedDescription } }
    }
}
struct Lists: Decodable { let lists: [PlaylistRef] }

struct SaveSheet: View {
    @ObservedObject var engine: Engine
    let video: Video
    @State private var lists: [PlaylistRef] = []
    @State private var saved = Set<String>()
    @State private var name = ""
    @State private var problem: String?
    @State private var loading = true
    var body: some View {
        List {
            Section {
                ForEach([PlaylistRef(id: "WL", title: "Watch later", count: "", picture: "")] + lists.filter { !["WL", "LL"].contains($0.id) }) { p in
                    Button { toggle(p.id) } label: {
                        HStack { Text(p.title).foregroundStyle(.white); Spacer(); Image(systemName: saved.contains(p.id) ? "checkmark.circle.fill" : "plus.circle").foregroundStyle(saved.contains(p.id) ? Look.accent : .secondary) }.contentShape(Rectangle())
                    }
                }
                if loading { ProgressView() }
            } footer: { if let problem { Text(problem) } }
            Section("New playlist") {
                HStack {
                    TextField("Name", text: $name)
                    Button("Create") { create() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty).foregroundStyle(Look.accent)
                }
            }
        }
        .sheetTitle("Save to playlist").presentationDetents([.medium, .large])
        .task { do { let p: Lists = try await engine.tube.ask("lists"); lists = p.lists } catch { problem = error.localizedDescription }; loading = false }
    }
    private func toggle(_ id: String) {
        let on = !saved.contains(id)
        if on { saved.insert(id) } else { saved.remove(id) }
        Task { do { try await engine.tube.run("listEdit", ["id": id, "video": video.id, "on": on]) } catch { if on { saved.remove(id) } else { saved.insert(id) }; problem = error.localizedDescription } }
    }
    private func create() {
        struct New: Decodable { let id: String }
        let title = name.trimmingCharacters(in: .whitespaces)
        Task {
            do { let n: New = try await engine.tube.ask("newList", ["title": title, "video": video.id]); lists.insert(PlaylistRef(id: n.id, title: title, count: "", picture: ""), at: 0); saved.insert(n.id); name = "" }
            catch { problem = error.localizedDescription }
        }
    }
}

// MARK: Chapters, queue, hidden

struct ChaptersSheet: View {
    let chapters: [Chapter]; let go: (Double) -> Void
    @ObservedObject var clock: Clock
    var body: some View {
        let now = chapters.last { $0.time <= clock.time }?.time
        List(chapters) { c in
            Button { go(c.time) } label: {
                HStack(spacing: 12) {
                    Picture(urls: [c.picture]).frame(width: 96, height: 54).clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.title).font(.subheadline.weight(.semibold)).foregroundStyle(c.time == now ? Look.accent : .white).lineLimit(2)
                        Text(clockText(c.time)).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.plain).sheetTitle("Chapters").presentationDetents([.medium, .large])
    }
}
func clockText(_ s: Double) -> String {
    let t = Int(max(0, s)); return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}

struct QueueSheet: View {
    @ObservedObject var engine: Engine
    var body: some View {
        List {
            ForEach(engine.queue) { v in
                HStack(spacing: 12) {
                    Picture(urls: Picture.cover(v.id)).frame(width: 96, height: 54).clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) { Text(v.title).font(.subheadline.weight(.semibold)).lineLimit(2); Text(v.channel).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                }
                .contentShape(Rectangle()).onTapGesture { engine.queue.removeAll { $0.id == v.id }; engine.play(v) }
            }
            .onMove { engine.queue.move(fromOffsets: $0, toOffset: $1) }
            .onDelete { engine.queue.remove(atOffsets: $0) }
        }
        .listStyle(.plain).environment(\.editMode, .constant(.active))
        .overlay { if engine.queue.isEmpty { Notice(title: "Queue is empty", detail: "Hold any video and tap Play next or Add to queue.") } }
        .sheetTitle("Up next").presentationDetents([.medium, .large])
    }
}

struct HiddenSheet: View {
    @ObservedObject var blocker: Blocker
    @State private var word = ""
    var body: some View {
        List {
            Section {
                ForEach(blocker.words, id: \.self) { Text($0) }.onDelete { for i in $0.map({ blocker.words[$0] }) { blocker.allow(word: i) } }
                HStack { TextField("Add a word", text: $word).onSubmit(add); Button("Add", action: add).disabled(word.trimmingCharacters(in: .whitespaces).isEmpty).foregroundStyle(Look.accent) }
            } header: { Text("Words in the title") } footer: { Text("Videos with these words in the title never show up.") }
            Section {
                ForEach(blocker.channels, id: \.self) { Text($0) }.onDelete { for i in $0.map({ blocker.channels[$0] }) { blocker.allow(channel: i) } }
                if blocker.channels.isEmpty { Text("None").foregroundStyle(.secondary) }
            } header: { Text("Channels") } footer: { Text("Hold a video and tap Hide to add its channel. Swipe left here to bring one back.") }
        }
        .sheetTitle("Hidden videos")
    }
    private func add() { blocker.block(word: word); word = "" }
}
