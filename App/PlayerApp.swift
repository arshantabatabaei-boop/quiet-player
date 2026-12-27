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
                .environment(\.engine, engine)
                .preferredColorScheme(.dark)
                .tint(.white)
                .onOpenURL { engine.open($0) }
                .alert(engine.linkProblem ?? "", isPresented: Binding(get: { engine.linkProblem != nil }, set: { if !$0 { engine.linkProblem = nil } })) { Button("OK") {} }
                .onChange(of: phase) { _, new in if new == .background { engine.wentToBackground() } else if new == .active { engine.cameBack() } }
        }
    }
}
