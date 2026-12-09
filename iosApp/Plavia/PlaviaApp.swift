import SwiftUI
import AVFoundation

@main
struct PlaviaApp: App {
    @StateObject private var player = PlayerManager.shared
    @StateObject private var library = LibraryStore.shared
    @ObservedObject private var theme = ThemeManager.shared

    init() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("Audio session configuration error: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(library)
                .preferredColorScheme(theme.theme.colorScheme)
        }
    }
}
