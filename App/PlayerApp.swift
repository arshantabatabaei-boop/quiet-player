import SwiftUI
import AVFoundation

@main
struct PlayerApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var page = PageModel()

    init() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("Audio session failed: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            TestScreen(page: page)
                .preferredColorScheme(.dark)
                .onChange(of: phase) { _, new in
                    if new == .background { page.keepPlaying() }
                }
        }
    }
}
