import SwiftUI

@main
struct ProbeApp: App {
    @Environment(\.scenePhase) private var phase

    init() { LogStore.shared.add("app", "App opened") }

    var body: some Scene {
        WindowGroup {
            TabView {
                PlaylistScreen().tabItem { Label("Playlist", systemImage: "music.note.list") }
                PlaybackScreen().tabItem { Label("Playback", systemImage: "play.circle") }
                CountsScreen().tabItem { Label("Counts", systemImage: "number") }
                LogScreen().tabItem { Label("Log", systemImage: "list.bullet") }
            }
            .onChange(of: phase, initial: true) { if phase == .active { PlaybackModel.shared.becameActive() } }
        }
    }
}
