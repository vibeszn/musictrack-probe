import SwiftUI

@main
struct ProbeApp: App {
    init() { LogStore.shared.add("app", "App opened") }

    var body: some Scene {
        WindowGroup {
            TabView {
                PlaylistScreen().tabItem { Label("Playlist", systemImage: "music.note.list") }
                CountsScreen().tabItem { Label("Counts", systemImage: "number") }
                LogScreen().tabItem { Label("Log", systemImage: "list.bullet") }
            }
        }
    }
}
