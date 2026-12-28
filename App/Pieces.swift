import Foundation

/// Puts the pieces of one track (picture or sound) back together. YouTube's player hands them over in small parts,
/// out of order after a jump and sometimes in more than one quality. Pieces go straight to disk, so memory stays small.
final class Pieces {
    private struct Part { let kind: Int, start: Double, length: Double, offset: UInt64, size: Int }
    private struct Kind { let head: Data, height: Int, scale: Double }
    private var kinds: [Kind] = [], now = -1
    private var parts: [Part] = []
    private var rest = Data() // bytes of a box that has not fully arrived
    private var moof: Data?, front = Data()
    private let raw: URL, handle: FileHandle
    private var end: UInt64 = 0

    init(_ raw: URL) throws {
        self.raw = raw
        FileManager.default.createFile(atPath: raw.path, contents: nil)
        handle = try FileHandle(forWritingTo: raw)
    }
    deinit { try? handle.close(); try? FileManager.default.removeItem(at: raw) }

    /// The player jumped and dropped what it was in the middle of.
    func cut() { rest = Data(); moof = nil }

    func add(_ d: Data) throws {
        rest.append(d)
        var at = 0
        while rest.count - at >= 8 {
            var size = Int(Self.u32(rest, at)), head = 8
            if size == 1 { guard rest.count - at >= 16 else { break }; size = Int(Self.u64(rest, at + 8)); head = 16 }
            guard size >= head, size < 200_000_000 else { rest = Data(); moof = nil; return } // not a box: wait for the next clean start
            guard rest.count - at >= size else { break }
            let s = rest.startIndex + at, box = Data(rest[s..<s + size])
            at += size
            switch Self.name(box, 4) {
            case "ftyp": front = box
            case "moov": begin(front + box)
            case "moof": moof = box
            case "mdat": if let m = moof, now >= 0 { try keep(m, box) }; moof = nil
            default: break
            }
        }
        if at > 0 { rest = Data(rest.dropFirst(at)) }
    }

    private func begin(_ head: Data) {
        if let i = kinds.firstIndex(where: { $0.head == head }) { now = i; return }
        var height = 0, scale = 1.0
        Self.walk(head, 0, head.count) { name, a, _ in
            if name == "mdhd" { scale = Double(Self.u32(head, a + (head[a + 8] == 1 ? 28 : 20))) }
            if name == "avc1" { height = Int(head[a + 34]) << 8 | Int(head[a + 35]) }
        }
        kinds.append(Kind(head: head, height: height, scale: scale)); now = kinds.count - 1
    }
    /// The header already states the full length, and Apple's reader would add the pieces on top of that.
    private static func unsized(_ head: Data) -> Data {
        var d = head
        walk(head, 0, head.count) { name, a, _ in
            guard let old = ["mvhd": 24, "tkhd": 28, "mdhd": 24, "mehd": 12][name] else { return }
            let long = head[a + 8] == 1, at = a + (long && name != "mehd" ? old + 8 : old)
            for i in at..<at + (long ? 8 : 4) where i < d.count { d[i] = 0 }
        }
        return d
    }
    private func keep(_ m: Data, _ body: Data) throws {
        var start: Double?, ticks = 0.0, each = 0.0
        Self.walk(m, 0, m.count) { name, a, _ in
            switch name {
            case "tfhd":
                let f = Self.u32(m, a + 8); var p = a + 16
                if f & 1 != 0 { p += 8 }; if f & 2 != 0 { p += 4 }
                if f & 8 != 0 { each = Double(Self.u32(m, p)) }
            case "tfdt": start = m[a + 8] == 1 ? Double(Self.u64(m, a + 12)) : Double(Self.u32(m, a + 12))
            case "trun":
                let f = Self.u32(m, a + 8), n = Int(Self.u32(m, a + 12)); var p = a + 16
                if f & 1 != 0 { p += 4 }; if f & 4 != 0 { p += 4 }
                let row = [0x100, 0x200, 0x400, 0x800].reduce(0) { $0 + (f & UInt32($1) != 0 ? 4 : 0) }
                if f & 0x100 == 0 { ticks += each * Double(n) } else { for i in 0..<n where p + i * row + 4 <= m.count { ticks += Double(Self.u32(m, p + i * row)) } }
            default: break
            }
        }
        guard let start else { return }
        let k = kinds[now], t = start / k.scale
        if parts.contains(where: { $0.kind == now && abs($0.start - t) < 0.001 }) { return }
        try handle.write(contentsOf: m); try handle.write(contentsOf: body)
        parts.append(Part(kind: now, start: t, length: ticks / k.scale, offset: end, size: m.count + body.count))
        end += UInt64(m.count + body.count)
    }

    private var best: Int? { Set(parts.map(\.kind)).max { kinds[$0].height < kinds[$1].height } }
    var height: Int { best.map { kinds[$0].height } ?? 0 }
    var bytes: UInt64 { end }
    /// The first moment that is still missing in the best quality, or nil when the track is whole.
    func gap(from: Double = 0, upTo total: Double) -> Double? {
        guard let best else { return from }
        var have = from
        for p in parts.filter({ $0.kind == best }).sorted(by: { $0.start < $1.start }) where p.start + p.length > from && p.start < total {
            if p.start > have + 0.3 { return have }
            have = max(have, p.start + p.length)
        }
        return have < total - 1 ? have : nil
    }
    /// Writes the pieces that cover the wanted time as one file that starts at zero, and returns the moment in the video where it starts.
    @discardableResult
    func finish(to out: URL, from: Double = 0, upTo: Double = .infinity) throws -> Double {
        guard let best else { throw CocoaError(.fileReadCorruptFile) }
        let use = parts.filter { $0.kind == best && $0.start + $0.length > from && $0.start < upTo }.sorted { $0.start < $1.start }
        guard let first = use.first?.start else { throw CocoaError(.fileReadCorruptFile) }
        try handle.synchronize()
        let source = try FileHandle(forReadingFrom: raw); defer { try? source.close() }
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let to = try FileHandle(forWritingTo: out); defer { try? to.close() }
        try to.write(contentsOf: Self.unsized(kinds[best].head))
        let back = UInt64((first * kinds[best].scale).rounded())
        for p in use {
            try autoreleasepool {
                try source.seek(toOffset: p.offset)
                try to.write(contentsOf: Self.moved(try source.read(upToCount: p.size) ?? Data(), back))
            }
        }
        return first
    }
    /// Apple's tools refuse a file whose first piece starts in the middle, so every piece is moved to the front by the same amount.
    private static func moved(_ d: Data, _ back: UInt64) -> Data {
        guard back > 0 else { return d }
        var x = d
        walk(d, 0, d.count) { name, a, _ in
            guard name == "tfdt" else { return }
            let long = d[a + 8] == 1, old = long ? u64(d, a + 12) : UInt64(u32(d, a + 12)), new = old >= back ? old - back : 0, n = long ? 8 : 4
            for i in 0..<n { x[a + 12 + i] = UInt8(truncatingIfNeeded: new >> UInt64((n - 1 - i) * 8)) }
        }
        return x
    }

    // MARK: MP4 boxes
    private static func u32(_ d: Data, _ i: Int) -> UInt32 { let s = d.startIndex + i; guard s + 4 <= d.endIndex else { return 0 }; return d[s..<s + 4].reduce(0) { $0 << 8 | UInt32($1) } }
    private static func u64(_ d: Data, _ i: Int) -> UInt64 { UInt64(u32(d, i)) << 32 | UInt64(u32(d, i + 4)) }
    private static func name(_ d: Data, _ i: Int) -> String { let s = d.startIndex + i; return s + 4 <= d.endIndex ? String(decoding: d[s..<s + 4], as: UTF8.self) : "" }
    private static let folders: [String: Int] = ["moov": 8, "trak": 8, "mdia": 8, "minf": 8, "stbl": 8, "stsd": 16, "moof": 8, "traf": 8, "mvex": 8]
    private static func walk(_ d: Data, _ from: Int, _ to: Int, _ see: (String, Int, Int) -> Void) {
        var a = from
        while a + 8 <= to {
            let size = Int(u32(d, a)); guard size >= 8, a + size <= to else { return }
            let n = name(d, a + 4); see(n, a, size)
            if let skip = folders[n] { walk(d, a + skip, a + size, see) }
            a += size
        }
    }
}
