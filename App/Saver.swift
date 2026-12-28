import SwiftUI
import AVKit
import Photos

struct Saved: Codable, Identifiable, Equatable {
    let id: String, title: String, channel: String, sound: Bool, bytes: Int, date: Date
    var key: String { id + (sound ? "-sound" : "") }
    var file: URL { Saver.folder.appending(path: key + (sound ? ".m4a" : ".mp4")) }
}
enum SaveKind: Equatable {
    case photos, offline, sound, clip(Double, Double)
    var name: String { switch self { case .photos: "Saving to Photos"; case .offline: "Saving for offline"; case .sound: "Saving the sound"; case .clip: "Saving the clip" } }
}

/// Loads a video in a hidden, silent player and keeps the pieces. YouTube cuts off plain downloads after 20 MB.
@MainActor
final class Saver: ObservableObject {
    struct Job: Equatable { let video: Video, kind: SaveKind; var part = 0.0; var joining = false }
    @Published private(set) var job: Job?
    @Published private(set) var items: [Saved] = []
    @Published var message: String?
    @Published private(set) var page: Page?

    static let folder: URL = { let u = URL.documentsDirectory.appending(path: "Saved"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()
    private var index: URL { Self.folder.appending(path: "list.json") }
    private let line = DispatchQueue(label: "saver") // pieces must be kept in the order they came
    private var bench: Bench?
    private var from = 0.0, until: Double?, heard = Date(), jumps: [Int: Int] = [:], watch: Task<Void, Never>?

    /// Touched only on the queue above.
    private final class Bench: @unchecked Sendable {
        let folder: URL, video: Pieces, audio: Pieces
        var problem: Error?
        init() throws {
            folder = URL.temporaryDirectory.appending(path: "save-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            video = try Pieces(folder.appending(path: "v.raw")); audio = try Pieces(folder.appending(path: "a.raw"))
        }
        deinit { try? FileManager.default.removeItem(at: folder) }
    }

    init() {
        if let d = try? Data(contentsOf: index), let all = try? JSONDecoder().decode([Saved].self, from: d) { items = all.filter { FileManager.default.fileExists(atPath: $0.file.path) } }
        for old in (try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent.hasPrefix("save-") { try? FileManager.default.removeItem(at: old) }
    }
    func has(_ id: String, sound: Bool) -> Bool { items.contains { $0.id == id && $0.sound == sound } }

    func start(_ v: Video, _ kind: SaveKind) {
        guard job == nil else { message = "One at a time. Wait until the other video is saved."; return }
        if (kind == .offline && has(v.id, sound: false)) || (kind == .sound && has(v.id, sound: true)) { message = "You already have this one."; return }
        job = Job(video: v, kind: kind)
        if let have = items.first(where: { $0.id == v.id && !$0.sound }) { // already on the phone, so nothing to load
            job?.joining = true
            Task { await finish(video: Join.Track(file: have.file), audio: Join.Track(file: have.file), keep: nil) }
            return
        }
        if case .clip(let a, let b) = kind { from = a; until = b } else { from = 0; until = nil }
        do { bench = try Bench() } catch { stop("There’s no room to save this."); return }
        jumps = [:]; heard = Date()
        let p = Page(role: "saver"); page = p
        p.onMessage = { [weak self] in self?.take($0) }
        p.onFailure = { [weak self] in self?.stop($0) }
        open(at: from)
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, let job = self.job, !job.joining else { return }
                if Date().timeIntervalSince(self.heard) > 40 { self.stop("YouTube stopped sending this video. Try again later."); return }
            }
        }
    }
    func cancel() { stop(nil) }
    private func open(at t: Double) { if let v = job?.video { page?.open("/watch", ["v": v.id].merging(t > 1 ? ["t": "\(Int(t))s"] : [:]) { a, _ in a }) } }
    private func stop(_ why: String?) {
        watch?.cancel(); watch = nil
        page?.web.stopLoading(); page?.web.load(URLRequest(url: URL(string: "about:blank")!)); page = nil
        bench = nil; job = nil; if let why { message = why }
    }

    private func take(_ m: [String: Any]) {
        guard let bench, let job, !job.joining else { return }
        if let track = m["cut"] as? String { line.async { (track == "audio" ? bench.audio : bench.video).cut() } }
        if let text = m["piece"] as? String, let track = m["track"] as? String {
            heard = Date()
            line.async { if let d = Data(base64Encoded: text) { do { try (track == "audio" ? bench.audio : bench.video).add(d) } catch { bench.problem = error } } }
        }
        if let why = m["blocked"] as? String { stop(why); return }
        guard let at = (m["at"] as? NSNumber)?.doubleValue, let loaded = (m["loaded"] as? NSNumber)?.doubleValue, let total = (m["total"] as? NSNumber)?.doubleValue, m["id"] as? String == job.video.id else { return }
        let end = min(until ?? total, total)
        if total > 6 * 3600 { stop("Videos over 6 hours are too long to save."); return }
        self.job?.part = max(job.part, min(0.99, (loaded - from) / max(1, end - from)))
        if loaded < end - 1 { if loaded - at > 4 { jump(loaded - 1) }; return }
        // The player reached the end. Look for holes, such as a start that came in low quality.
        let from = from, sound = job.kind == .sound
        line.async { [weak self] in
            let problem = bench.problem, hole = bench.audio.gap(from: from, upTo: end) ?? (sound ? nil : bench.video.gap(from: from, upTo: end))
            Task { @MainActor in
                guard let self, self.bench === bench, self.job?.joining == false else { return }
                if problem != nil { self.stop("There’s no room to save this."); return }
                guard let hole else { self.assemble(bench); return }
                let n = self.jumps[Int(hole), default: 0]; self.jumps[Int(hole)] = n + 1
                switch n % 8 { // give each try a few seconds before the next
                case 0: self.jump(hole)
                case 6 where n < 16: self.open(at: hole) // start the page over at the hole
                default: if n > 30 { self.stop("A part of this video didn’t come through. Try again.") }
                }
            }
        }
    }
    private func jump(_ t: Double) { page?.run("window.__jump && window.__jump(\(max(0, t)))") }

    private func assemble(_ bench: Bench) {
        job?.joining = true
        page?.web.load(URLRequest(url: URL(string: "about:blank")!)); page = nil; watch?.cancel()
        let v = bench.folder.appending(path: "v.mp4"), a = bench.folder.appending(path: "a.mp4"), sound = job?.kind == .sound
        let from = from, end = until ?? .infinity
        line.async { [weak self] in
            let at = try? bench.audio.finish(to: a, from: from, upTo: end), vt = sound ? 0 : try? bench.video.finish(to: v, from: from, upTo: end)
            Task { @MainActor in
                guard let self, self.bench === bench else { return }
                if let at, let vt { await self.finish(video: sound ? nil : Join.Track(file: v, start: vt), audio: Join.Track(file: a, start: at), keep: bench) } else { self.stop("There’s no room to save this.") }
            }
        }
    }
    private func finish(video: Join.Track?, audio: Join.Track, keep: Bench?) async {
        guard let job else { return }
        let v = job.video
        defer { withExtendedLifetime(keep) {} }
        do {
            switch job.kind {
            case .offline, .sound:
                let sound = job.kind == .sound
                var s = Saved(id: v.id, title: v.title, channel: v.channel, sound: sound, bytes: 0, date: Date())
                try await Join.run(video: sound ? nil : video, audio: audio, to: s.file)
                s = Saved(id: v.id, title: v.title, channel: v.channel, sound: sound, bytes: (try? s.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0, date: Date())
                items.insert(s, at: 0); store(); stop(sound ? "Sound saved. It’s under Saved on the You page." : "Saved. Watch it without internet under Saved on the You page.")
            case .photos, .clip:
                let out = URL.temporaryDirectory.appending(path: "save-" + UUID().uuidString + ".mp4")
                defer { try? FileManager.default.removeItem(at: out) }
                if case .clip(let a, let b) = job.kind { try await Join.run(video: video, audio: audio, to: out, from: a, until: b) } else { try await Join.run(video: video, audio: audio, to: out) }
                let may = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard may == .authorized || may == .limited else { stop("Allow Photos for this app in the iPhone’s Settings, then try again."); return }
                try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: out) }
                stop("It’s in your Photos.")
            }
        } catch { print("save failed", error); stop("Couldn’t save this video. Try again.") }
    }
    func delete(_ s: Saved) { try? FileManager.default.removeItem(at: s.file); items.removeAll { $0.key == s.key }; store() }
    private func store() { try? JSONEncoder().encode(items).write(to: index, options: .atomic) }
}

// MARK: Screens

struct DownloadSheet: View {
    @ObservedObject var saver: Saver
    let video: Video, length: Double, now: Double
    @State private var from = 0.0
    @State private var until = 0.0
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            Section {
                row("Save to Photos", "photo.on.rectangle") { .photos }
                row("Watch offline", "arrow.down.circle") { .offline }
                row("Sound only", "music.note") { .sound }
            } footer: { Text("Up to 1080p. Keep the app open while it saves.") }
            if length > 5 {
                Section {
                    line("Start", $from, 0...max(1, until - 1))
                    line("End", $until, min(from + 1, length - 0.5)...length)
                    row("Save \(clockText(until - from)) clip to Photos", "scissors") { .clip(from, until) }
                } header: { Text("Clip") }
            }
        }
        .sheetTitle("Save").presentationDetents([.medium, .large])
        .onAppear { from = min(now, max(0, length - 15)); until = min(length, from + 15) }
    }
    private func row(_ t: String, _ icon: String, _ kind: @escaping () -> SaveKind) -> some View {
        Button { saver.start(video, kind()); dismiss() } label: { Label(t, systemImage: icon).foregroundStyle(.white).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
    }
    private func line(_ t: String, _ v: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack(spacing: 10) {
            Text(t).frame(width: 44, alignment: .leading)
            Slider(value: v, in: range).tint(Look.accent).accessibilityLabel(t).accessibilityValue(clockText(v.wrappedValue))
            Stepper(clockText(v.wrappedValue), value: v, in: range, step: 1).labelsHidden()
            Text(clockText(v.wrappedValue)).font(.footnote.monospacedDigit()).foregroundStyle(.secondary).frame(width: 54, alignment: .trailing)
        }
    }
}

/// Sits above the tab bar while a video is being saved.
struct SavingBar: View {
    @ObservedObject var saver: Saver
    var body: some View {
        if let j = saver.job {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(j.joining ? "Almost done" : "\(j.kind.name), \(Int(j.part * 100))%").font(.footnote.weight(.semibold)).monospacedDigit()
                    ProgressView(value: j.joining ? 1 : j.part).tint(Look.accent)
                }
                if !j.joining { Button { saver.cancel() } label: { Image(systemName: "xmark").frame(width: 40, height: 40).contentShape(Rectangle()) }.accessibilityLabel("Stop saving") }
            }
            .padding(.leading, 14).padding(.trailing, j.joining ? 14 : 4).frame(height: 52).background(Look.raised, in: RoundedRectangle(cornerRadius: 14)).padding(.horizontal, 14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
/// Holds the hidden page while it works; WebKit only loads video for a page that is on screen.
struct SavingPage: View {
    @ObservedObject var saver: Saver
    var body: some View { if let p = saver.page { WebView(view: p.web).id(ObjectIdentifier(p)).accessibilityHidden(true) } }
}

struct SavedSheet: View {
    @ObservedObject var engine: Engine
    @ObservedObject var saver: Saver
    @State private var open: Saved?
    var body: some View {
        List {
            ForEach(saver.items, id: \.key) { s in
                Button { if engine.playing { engine.toggle() }; open = s } label: {
                    HStack(spacing: 12) {
                        ZStack { Look.raised; if s.sound { Image(systemName: "music.note") } else { Picture(urls: Picture.cover(s.id)) } }.frame(width: 96, height: 54).clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text("\(s.channel) · \(s.bytes.formatted(.byteCount(style: .file)))").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        ShareLink(item: s.file) { Image(systemName: "square.and.arrow.up").frame(width: 40, height: 40) }.buttonStyle(.borderless)
                    }
                }
            }
            .onDelete { for s in $0.map({ saver.items[$0] }) { saver.delete(s) } }
        }
        .listStyle(.plain)
        .overlay { if saver.items.isEmpty { Notice(title: "Nothing saved yet", detail: "Open a video, tap Download and pick Watch offline or Sound only.") } }
        .sheetTitle("Saved")
        .fullScreenCover(item: $open) { LocalPlayer(file: $0.file).ignoresSafeArea() }
    }
}

struct LocalPlayer: UIViewControllerRepresentable {
    let file: URL
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let c = AVPlayerViewController(), p = AVPlayer(url: file)
        p.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible // keeps the sound when the phone locks
        c.player = p; c.canStartPictureInPictureAutomaticallyFromInline = true
        p.play(); return c
    }
    func updateUIViewController(_ c: AVPlayerViewController, context: Context) {}
    static func dismantleUIViewController(_ c: AVPlayerViewController, coordinator: ()) { c.player?.pause() }
}

struct SaverMessage: ViewModifier {
    @ObservedObject var saver: Saver
    func body(content: Content) -> some View {
        content.alert(saver.message ?? "", isPresented: Binding(get: { saver.message != nil }, set: { if !$0 { saver.message = nil } })) { Button("OK") {} }
    }
}
