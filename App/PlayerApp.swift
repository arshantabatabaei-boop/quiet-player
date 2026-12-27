import SwiftUI
import AVFoundation

@main
struct PlayerApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var engine = Engine()

    init() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch { print("Audio session failed: \(error)") }
    }

    var body: some Scene {
        WindowGroup {
            RootView(engine: engine)
                .preferredColorScheme(.dark)
                .tint(.white)
                .onChange(of: phase) { _, new in if new == .background { engine.wentToBackground() } }
        }
    }
}
