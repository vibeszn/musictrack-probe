import SwiftUI

@main
struct ProbeApp: App {
    var body: some Scene {
        WindowGroup { AboutScreen() }
    }
}

/// Milestone 1: shows which build is running and on what, to prove the build-to-phone route works.
struct AboutScreen: View {
    var body: some View {
        NavigationStack {
            List {
                LabeledContent("Version", value: DeviceInfo.appVersion)
                LabeledContent("Build", value: DeviceInfo.appBuild)
                LabeledContent("iOS", value: DeviceInfo.systemVersion)
                LabeledContent("iOS build", value: DeviceInfo.systemBuild)
                LabeledContent("Model", value: DeviceInfo.model)
            }
            .navigationTitle("MusicTrack Probe")
        }
    }
}
