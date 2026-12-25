import MediaPlayer
import MusicKit
import SwiftUI

/// Permission for both frameworks. iOS shows one prompt, but each reports its own status.
@MainActor
final class Access: ObservableObject {
    static let shared = Access()
    @Published private(set) var musicKit = MusicAuthorization.currentStatus
    @Published private(set) var mediaPlayer = MPMediaLibrary.authorizationStatus()

    var granted: Bool { musicKit == .authorized && mediaPlayer == .authorized }

    var mediaPlayerText: String {
        switch mediaPlayer {
        case .notDetermined: return "notDetermined"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .authorized: return "authorized"
        @unknown default: return "unknown \(mediaPlayer.rawValue)"
        }
    }

    func refresh() {
        musicKit = MusicAuthorization.currentStatus
        mediaPlayer = MPMediaLibrary.authorizationStatus()
    }

    func request() async {
        musicKit = await MusicAuthorization.request()
        mediaPlayer = await MPMediaLibrary.requestAuthorization()
        LogStore.shared.add("access", "MusicKit \(musicKit.rawValue), MediaPlayer \(mediaPlayerText)")
    }
}
