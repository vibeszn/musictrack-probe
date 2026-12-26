import MediaPlayer
import MusicKit
import SwiftUI

enum PlayerMethod: String, CaseIterable { case musicKit = "MusicKit", mediaPlayer = "MediaPlayer" }
enum PlayerAction: String { case play = "Play", next = "Play next", end = "Add to end" }

/// Kept between launches, so the queue can still be checked after the app is force-quit.
struct SavedPlayback: Codable {
    var albums: [SavedAlbum] = []
    var expected = ExpectedQueue()
    /// The question to answer about the last action, until it is answered.
    var question: String?
}

/// Controls the Music app. It changes only what is playing: nothing here can change the library.
@MainActor
final class PlaybackModel: ObservableObject {
    static let shared = PlaybackModel()

    @Published private(set) var saved = SavedPlayback()
    @Published private(set) var busy: String?
    @Published private(set) var problem: String?
    @Published private(set) var nowText = ""
    private var lastID: String?
    private var watching = false
    private let log = LogStore.shared
    private let mp = MPMusicPlayerController.systemMusicPlayer

    private init() {
        do {
            let url = try appFile("playback.json")
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            saved = try JSONDecoder().decode(SavedPlayback.self, from: Data(contentsOf: url))
        } catch {
            problem = "Could not read the saved playback details: \(errorText(error))"
        }
    }

    // MARK: What is playing

    /// Called whenever the app comes to the front, including after a force-quit.
    func becameActive() {
        guard Access.shared.granted else { return }
        if !watching {
            watching = true
            for name in [Notification.Name.MPMusicPlayerControllerNowPlayingItemDidChange,
                         .MPMusicPlayerControllerPlaybackStateDidChange] {
                NotificationCenter.default.addObserver(forName: name, object: mp, queue: .main) { _ in
                    Task { @MainActor in PlaybackModel.shared.look("song or state changed") }
                }
            }
            mp.beginGeneratingPlaybackNotifications()
        }
        look("app came to the front", always: true)
    }

    /// Logs the current song when it differs from the last one seen, or always when asked to.
    func look(_ why: String, always: Bool = false) {
        guard Access.shared.granted, busy == nil || always else { return }
        let id = currentID
        let changed = id != lastID
        lastID = id
        let verdict = saved.expected.started(id)
        nowText = "\(mp.nowPlayingItem?.title ?? "Nothing") · \(stateText)\nQueue check: \(verdict)"
        guard changed || always else { return }
        log.add("player", "Now \(mp.nowPlayingItem?.title ?? "nothing") (\(why)): \(verdict)", state())
        keep()
    }

    private var currentID: String? { mp.nowPlayingItem.map { String($0.persistentID) } }

    private var stateText: String {
        switch mp.playbackState {
        case .stopped: return "stopped"
        case .playing: return "playing"
        case .paused: return "paused"
        case .interrupted: return "interrupted"
        case .seekingForward: return "seekingForward"
        case .seekingBackward: return "seekingBackward"
        @unknown default: return "unknown \(mp.playbackState.rawValue)"
        }
    }

    /// Both frameworks' view of the Music app.
    private func state() -> JSONValue {
        let kit = SystemMusicPlayer.shared
        let entry = kit.queue.currentEntry
        let index = mp.indexOfNowPlayingItem
        return .object([
            "mediaPlayer": .object([
                "title": .of(mp.nowPlayingItem?.title), "album": .of(mp.nowPlayingItem?.albumTitle),
                "persistentID": .of(currentID), "storeID": .of(mp.nowPlayingItem?.playbackStoreID),
                "index": index == NSNotFound ? .null : .int(index), "state": .string(stateText),
                "time": mp.currentPlaybackTime.isFinite ? .double(mp.currentPlaybackTime) : .null,
                "shuffle": .int(mp.shuffleMode.rawValue), "repeat": .int(mp.repeatMode.rawValue),
            ]),
            "musicKit": .object([
                "title": .of(entry?.title), "itemID": .of(entry?.item?.id.rawValue), "entryID": .of(entry?.id),
                "status": .string(String(describing: kit.state.playbackStatus)),
                "shuffle": .of(kit.state.shuffleMode.map { String(describing: $0) }),
                "repeat": .of(kit.state.repeatMode.map { String(describing: $0) }),
            ]),
            "expectedNext": .array(saved.expected.upcoming(3).map { .string($0) }),
        ])
    }

    // MARK: Albums

    func choose(_ choice: AlbumChoice) {
        guard !saved.albums.contains(where: { $0.id == choice.id }) else { return }
        saved.albums.append(SavedAlbum(id: choice.id, title: choice.title, artist: choice.artist, count: choice.count))
        keep()
    }

    func forget(_ album: SavedAlbum) {
        saved.albums.removeAll { $0.id == album.id }
        keep()
    }

    // MARK: Actions

    /// `wholeAlbum` sends MusicKit's album object instead of the library's tracks. In the playlist test that brought in
    /// songs that aren't in the library.
    func act(_ action: PlayerAction, _ albums: [SavedAlbum], with method: PlayerMethod, wholeAlbum: Bool) async {
        let whole = wholeAlbum && method == .musicKit
        let how = method.rawValue + (whole ? ", album object" : ", library tracks")
        let what = "\(action.rawValue): \(albums.map(\.title).joined(separator: " + ")) (\(how))"
        guard busy == nil, !albums.isEmpty else { return }
        busy = what
        problem = nil
        let start = Date()
        log.add("player", "Started: \(what)", state())
        do {
            var block: [QueueTrack] = []
            let current: String?
            switch method {
            case .musicKit:
                var loadedAlbums: [Album] = []
                var tracks: [Track] = []
                for album in albums {
                    let loaded = try await MusicKitLibrary.load(album.choice)
                    try check(loaded.tracks.count, album)
                    loadedAlbums.append(loaded.album)
                    tracks += loaded.tracks
                    block += loaded.tracks.map {
                        QueueTrack(id: MusicKitLibrary.json($0.playParameters)["musicKit_persistentID"].text ?? $0.id.rawValue,
                                   title: $0.title)
                    }
                }
                current = currentID
                if whole { try await musicKit(action, loadedAlbums) } else { try await musicKit(action, tracks) }
            case .mediaPlayer:
                var items: [MPMediaItem] = []
                for album in albums {
                    let found = try await MediaPlayerLibrary.items(albumID: album.id)
                    try check(found.count, album)
                    items += found
                }
                block = items.map { QueueTrack(id: String($0.persistentID), title: $0.title ?? "") }
                current = currentID
                try await mediaPlayer(action, items)
            }
            let took = Int(Date().timeIntervalSince(start) * 1000)
            switch action {
            case .play: saved.expected.play(block)
            case .next: saved.expected.next(block, current: current)
            case .end: saved.expected.end(block, current: current)
            }
            let titles = "\(block.count) tracks, first \"\(block.first?.title ?? "")\", last \"\(block.last?.title ?? "")\""
            switch action {
            case .play: saved.question = "\(what)\nIs the first song playing, with the rest queued in order? \(titles)"
            case .next: saved.question = "\(what)\nDo these come straight after the current song, with the old queue after them? \(titles)"
            case .end: saved.question = "\(what)\nAre these at the end of the queue, in order? \(titles)"
            }
            log.add("player", "Accepted: \(what), \(took) ms, \(block.count) tracks expected", .object([
                "sent": .array(block.map { .object(["id": .string($0.id), "title": .string($0.title)]) }),
                "currentBefore": .of(current),
            ]))
        } catch {
            problem = "\(what) failed\n\(errorText(error))"
            log.add(what, error: error)
        }
        // The Music app takes a moment to report the new song.
        try? await Task.sleep(for: .seconds(2))
        look("2 s after \(action.rawValue)", always: true)
        busy = nil
        keep()
    }

    func answer(_ verdict: String, note: String) {
        guard let question = saved.question else { return }
        log.add("verdict", "\(verdict): \(question)" + (note.isEmpty ? "" : "\nNote: \(note)"), state())
        saved.question = nil
        keep()
    }

    // MARK: Parts

    /// Offline, the library can look smaller, so a short album stops the action before anything is sent.
    private func check(_ count: Int, _ album: SavedAlbum) throws {
        guard count == album.count else {
            throw ProbeError("Stopped, nothing was sent. \(album.title) shows \(count) tracks instead of \(album.count). Are you offline?")
        }
    }

    private func musicKit<Item: PlayableMusicItem>(_ action: PlayerAction, _ items: [Item]) async throws {
        try await withTimeout(30, "MusicKit \(action.rawValue) (it may still happen)") {
            let player = SystemMusicPlayer.shared
            switch action {
            case .play:
                player.state.shuffleMode = .off
                player.queue = MusicPlayer.Queue(for: items)
                try await player.play()
            case .next: try await player.queue.insert(items, position: .afterCurrentEntry)
            case .end: try await player.queue.insert(items, position: .tail)
            }
        }
    }

    /// `prepend` and `append` report no errors, so only the song check and the user can tell whether they worked.
    private func mediaPlayer(_ action: PlayerAction, _ items: [MPMediaItem]) async throws {
        let queue = MPMusicPlayerMediaItemQueueDescriptor(itemCollection: MPMediaItemCollection(items: items))
        switch action {
        case .play:
            mp.shuffleMode = .off
            mp.setQueue(with: queue)
            try await withTimeout(30, "MediaPlayer prepareToPlay") {
                try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                    MPMusicPlayerController.systemMusicPlayer.prepareToPlay { error in
                        if let error { done.resume(throwing: error) } else { done.resume() }
                    }
                }
            }
            mp.play()
        case .next: mp.prepend(queue)
        case .end: mp.append(queue)
        }
    }

    private func keep() {
        do { try JSONEncoder().encode(saved).write(to: try appFile("playback.json"), options: .atomic) } catch {
            problem = "Could not save the playback details: \(errorText(error))"
        }
    }
}

struct PlaybackScreen: View {
    @ObservedObject private var model = PlaybackModel.shared
    @ObservedObject private var access = Access.shared
    @ObservedObject private var log = LogStore.shared
    @AppStorage("playerMethod") private var method = PlayerMethod.musicKit
    @AppStorage("wholeAlbum") private var wholeAlbum = false
    @State private var picking = false
    @State private var note = ""

    var body: some View {
        NavigationStack {
            List {
                if let text = log.problem { ErrorText(text) }
                if !access.granted {
                    Text("Allow access on the Counts tab first.")
                } else {
                    nowSection
                    if let question = model.saved.question { questionSection(question) }
                    methodSection
                    albumSection
                }
            }
            .navigationTitle("Playback")
            .sheet(isPresented: $picking) {
                AlbumPicker { choice in
                    picking = false
                    model.choose(choice)
                }
            }
        }
    }

    private var nowSection: some View {
        Section("Music app") {
            if let busy = model.busy { HStack { ProgressView(); Text(busy).font(.footnote) } }
            if let text = model.problem { ErrorText(text) }
            Text(model.nowText.isEmpty ? "Not read yet" : model.nowText).font(.footnote)
            let next = model.saved.expected.upcoming(3)
            if !next.isEmpty { Text("Should come next: " + next.joined(separator: " → ")).font(.footnote) }
            Button("Check now") { model.look("by hand", always: true) }.disabled(model.busy != nil)
        }
    }

    private func questionSection(_ question: String) -> some View {
        Section("Look at the queue in the Music app") {
            Text(question).font(.footnote)
            TextField("Note: what you see, if it's wrong", text: $note, axis: .vertical)
            HStack {
                Button("Right") { answer("RIGHT") }
                Spacer()
                Button("Wrong", role: .destructive) { answer("WRONG") }
            }
            .buttonStyle(.bordered)
        }
        .disabled(model.busy != nil)
    }

    private func answer(_ verdict: String) {
        model.answer(verdict, note: note)
        note = ""
    }

    private var methodSection: some View {
        Section("How") {
            Picker("Method", selection: $method) {
                ForEach(PlayerMethod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Send the album object (MusicKit only)", isOn: $wholeAlbum).disabled(method != .musicKit)
            Text("Play also turns shuffle off in the Music app.").font(.footnote)
        }
        .disabled(model.busy != nil)
    }

    private var albumSection: some View {
        Section("Albums, in order") {
            ForEach(model.saved.albums) { album in
                VStack(alignment: .leading) {
                    Text(album.title)
                    Text("\(album.count) tracks").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Play") { act(.play, [album]) }
                        Button("Next") { act(.next, [album]) }
                        Button("End") { act(.end, [album]) }
                        Spacer()
                        Button("Forget", role: .destructive) { model.forget(album) }
                    }
                    .buttonStyle(.bordered)
                    .font(.footnote)
                }
            }
            Button("Add album to this list") { picking = true }
            Button("Play all in order") { act(.play, model.saved.albums) }.disabled(model.saved.albums.count < 2)
            Button("Add all to the end, in order") { act(.end, model.saved.albums) }.disabled(model.saved.albums.count < 2)
        }
        .disabled(model.busy != nil)
    }

    private func act(_ action: PlayerAction, _ albums: [SavedAlbum]) {
        Task { await model.act(action, albums, with: method, wholeAlbum: wholeAlbum) }
    }
}
