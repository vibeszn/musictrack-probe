import SwiftUI

@main
struct ProbeApp: App {
    init() { LogStore.shared.add("app", "App opened") }

    var body: some Scene {
        WindowGroup {
            TabView {
                CountsScreen().tabItem { Label("Counts", systemImage: "number") }
                LogScreen().tabItem { Label("Log", systemImage: "list.bullet") }
            }
        }
    }
}
