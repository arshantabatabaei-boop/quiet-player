import Foundation

/// How long you watched, per day and channel. Kept on this phone only.
@MainActor
final class Stats: ObservableObject {
    @Published private(set) var days: [String: [String: Double]] = [:]
    /// Minutes a day, 0 is no limit.
    @Published var limit: Int { didSet { store.set(limit, forKey: "watchLimit") } }
    private var live: [String: [String: Double]] = [:] // counted here and published seldom, so lists don't redraw every tick
    private var last: Date?, saved = Date.distantPast
    private var allowed: String // the day you chose to keep watching
    private let store: UserDefaults

    init(store: UserDefaults = .standard) {
        self.store = store
        limit = store.integer(forKey: "watchLimit")
        allowed = store.string(forKey: "watchAllowed") ?? ""
        if let d = store.data(forKey: "watchDays"), let all = try? JSONDecoder().decode([String: [String: Double]].self, from: d) { live = all; days = all }
    }
    static func key(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    /// Called on every clock tick. Real time counts, so double speed is not double time.
    func tick(channel: String, playing: Bool, now: Date = Date()) {
        defer { last = playing ? now : nil }
        guard playing, let last else { return }
        let step = now.timeIntervalSince(last)
        guard step > 0, step < 5 else { return } // a longer gap means it was not playing
        live[Self.key(now), default: [:]][channel.isEmpty ? "Unknown" : channel, default: 0] += step
        if now.timeIntervalSince(saved) > 15 { saved = now; save() }
    }
    func save() {
        if live.count > 90 { for k in live.keys.sorted().dropLast(90) { live[k] = nil } }
        days = live
        store.set(try? JSONEncoder().encode(live), forKey: "watchDays")
    }
    func total(_ d: Date) -> Double { live[Self.key(d)]?.values.reduce(0, +) ?? 0 }
    func over(now: Date = Date()) -> Bool { limit > 0 && allowed != Self.key(now) && total(now) >= Double(limit) * 60 }
    func allowToday(now: Date = Date()) { allowed = Self.key(now); store.set(allowed, forKey: "watchAllowed") }
    func week(now: Date = Date()) -> [(day: Date, minutes: Double)] {
        (0..<7).reversed().compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: now) }.map { ($0, total($0) / 60) }
    }
    func top(now: Date = Date()) -> [(channel: String, seconds: Double)] {
        var sum: [String: Double] = [:]
        for d in week(now: now) { for (c, s) in live[Self.key(d.day)] ?? [:] { sum[c, default: 0] += s } }
        return sum.sorted { $0.value > $1.value }.prefix(5).map { ($0.key, $0.value) }
    }
    func clear() { live = [:]; last = nil; save() }
    static func text(_ seconds: Double) -> String {
        let m = Int(seconds / 60)
        return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }
    /// Example numbers for the layout check, never saved.
    func sample() {
        for (i, m) in [42.0, 95, 18, 63, 120, 35, 51].enumerated() {
            guard let d = Calendar.current.date(byAdding: .day, value: -i, to: Date()) else { continue }
            live[Self.key(d)] = ["Blender": m * 30, "Lofi Girl": m * 20, "Veritasium": m * 10]
        }
        days = live
    }
}
