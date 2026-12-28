import SwiftUI

struct Line: Identifiable, Equatable { let time: Double, text: String; var id: Double { time } }

/// What is said in a video, from YouTube's own captions.
enum Transcript {
    static func load(_ id: String, visitor: String) async throws -> [Line] {
        let version = "1.65.10", agent = "com.google.android.apps.youtube.vr.oculus/\(version) (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
        var r = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        r.httpMethod = "POST"; r.timeoutInterval = 15
        for (k, v) in ["Content-Type": "application/json", "User-Agent": agent, "X-Goog-Visitor-Id": visitor, "X-YouTube-Client-Name": "28", "X-YouTube-Client-Version": version] { r.setValue(v, forHTTPHeaderField: k) }
        let client: [String: Any] = ["clientName": "ANDROID_VR", "clientVersion": version, "deviceMake": "Oculus", "deviceModel": "Quest 3", "androidSdkVersion": 32, "osName": "Android", "osVersion": "12L", "userAgent": agent, "hl": "en", "gl": "US", "visitorData": visitor]
        r.httpBody = try JSONSerialization.data(withJSONObject: ["videoId": id, "contentCheckOk": true, "racyCheckOk": true, "context": ["client": client]] as [String: Any])
        let net = URLSession(configuration: .ephemeral)
        let j = try JSONSerialization.jsonObject(with: try await net.data(for: r).0) as? [String: Any]
        let tracks = ((j?["captions"] as? [String: Any])?["playerCaptionsTracklistRenderer"] as? [String: Any])?["captionTracks"] as? [[String: Any]] ?? []
        guard let track = tracks.first(where: { $0["kind"] == nil }) ?? tracks.first, let s = track["baseUrl"] as? String, var u = URLComponents(string: s) else { throw Plain("This video has no transcript.") }
        u.queryItems = (u.queryItems ?? []).filter { $0.name != "fmt" } + [URLQueryItem(name: "fmt", value: "json3")]
        var c = URLRequest(url: u.url!); c.setValue(agent, forHTTPHeaderField: "User-Agent")
        return try read(try await net.data(for: c).0)
    }
    static func read(_ d: Data) throws -> [Line] {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw Plain("YouTube didn’t send the transcript. Try again later.") }
        var out: [Line] = []
        for e in j["events"] as? [[String: Any]] ?? [] {
            let t = (e["segs"] as? [[String: Any]] ?? []).compactMap { $0["utf8"] as? String }.joined().replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            let at = ((e["tStartMs"] as? NSNumber)?.doubleValue ?? 0) / 1000
            if !t.isEmpty, at > out.last?.time ?? -1 { out.append(Line(time: at, text: t)) }
        }
        return out
    }
}

struct TranscriptSheet: View {
    @ObservedObject var engine: Engine
    let id: String, go: (Double) -> Void
    @State private var lines: [Line] = []
    @State private var problem: String?
    @State private var words = ""
    var body: some View {
        let q = words.trimmingCharacters(in: .whitespaces)
        let shown = q.isEmpty ? lines : lines.enumerated().filter { i, l in // a phrase can run over into the next line
            l.text.localizedCaseInsensitiveContains(q) || (i + 1 < lines.count && !lines[i + 1].text.localizedCaseInsensitiveContains(q) && (l.text + " " + lines[i + 1].text).localizedCaseInsensitiveContains(q))
        }.map(\.element)
        List(shown) { l in
            Button { go(l.time) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(clockText(l.time)).font(.footnote.monospacedDigit()).foregroundStyle(Look.accent).frame(width: 58, alignment: .leading)
                    Text(l.text).font(.subheadline).foregroundStyle(.white)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if let problem { Notice(title: "No transcript", detail: problem) } else if lines.isEmpty { ProgressView() }
            else if shown.isEmpty { Notice(title: "Not said in this video", detail: "Nothing matches “\(q)”.") }
        }
        .searchable(text: $words, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search what is said")
        .sheetTitle("Transcript").presentationDetents([.medium, .large])
        .task {
            do { lines = try await Transcript.load(id, visitor: await engine.tube.visitor()); if lines.isEmpty { problem = "This video has no transcript." } }
            catch { problem = error.localizedDescription }
        }
    }
}
