import Foundation

struct Halfway: Codable, Identifiable, Equatable {
    let id: String
    var title: String, channel: String
    var time: Double, duration: Double
    var part: Double { duration > 0 ? min(time / duration, 1) : 0 }
    var left: String {
        let m = Int(((duration - time) / 60).rounded(.up))
        return m < 60 ? "\(m) min left" : "\(m / 60) h \(m % 60) min left"
    }
}

/// Videos you started and didn't finish. Kept on this phone only.
@MainActor
final class Unfinished: ObservableObject {
    @Published private(set) var items: [Halfway] = []
    private let store: UserDefaults
    private let key = "unfinished"

    init(store: UserDefaults = .standard) {
        self.store = store
        if let d = store.data(forKey: key), let all = try? JSONDecoder().decode([Halfway].self, from: d) { items = all }
    }
    func start(of id: String) -> Double? { items.first { $0.id == id }?.time }

    /// Called on every clock tick, so it only writes when the position moved 10 seconds or the video ended.
    func note(id: String, title: String, channel: String, time: Double, duration: Double) {
        guard duration >= 60, !title.isEmpty else { return }
        if time / duration > 0.95 { remove(id); return }
        guard time >= 30 else { return } // a quick look doesn't count, and an old position survives the first seconds
        if let old = items.first, old.id == id, abs(old.time - time) < 10 { return }
        items.removeAll { $0.id == id }
        items.insert(Halfway(id: id, title: title, channel: channel, time: time, duration: duration), at: 0)
        items = Array(items.prefix(20))
        save()
    }
    func remove(_ id: String) {
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }; save()
    }
    func clear() { items = []; save() }
    /// Example entries for the layout check, never saved.
    func sample() {
        items = [Halfway(id: "aqz-KE-bpKQ", title: "Big Buck Bunny 60fps 4K, the official Blender Foundation short film", channel: "Blender", time: 260, duration: 635),
                 Halfway(id: "eRsGyueVLvQ", title: "Sintel", channel: "Blender", time: 700, duration: 5888)]
    }
    private func save() { store.set(try? JSONEncoder().encode(items), forKey: key) }
}
