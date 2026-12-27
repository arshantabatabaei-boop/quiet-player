import Foundation

/// A YouTube address someone shared or pasted.
enum Link: Equatable {
    case video(id: String, at: Double?), short

    init?(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(where: \.isWhitespace), let c = URLComponents(string: t.contains("://") ? t : "https://" + t), let h = c.host?.lowercased() else { return nil }
        let p = c.path.split(separator: "/").map(String.init)
        func q(_ n: String) -> String? { c.queryItems?.first { $0.name == n }?.value }
        let id: String?
        if h == "youtu.be" { id = p.first }
        else if ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"].contains(h) {
            if p.first == "shorts" { self = .short; return }
            id = ["live", "embed"].contains(p.first ?? "") ? p.last : q("v")
        } else { return nil }
        guard let id, id.count == 11, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        self = .video(id: id, at: (q("t") ?? q("start")).flatMap(Self.seconds))
    }
    /// Reads 90, 90s and 1h2m3s.
    static func seconds(_ s: String) -> Double? {
        if let n = Double(s) { return n >= 0 && n.isFinite ? n : nil }
        var total = 0.0, digits = ""
        for ch in s {
            if ch.isNumber { digits.append(ch); continue }
            guard let n = Double(digits), let by = ["h": 3600.0, "m": 60, "s": 1][ch] else { return nil }
            total += n * by; digits = ""
        }
        return digits.isEmpty && !s.isEmpty ? total : nil
    }
}
