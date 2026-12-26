import MediaPlayer
import MusicKit
import SwiftUI

/// What the app remembers between launches and updates. Deleting the app deletes it.
struct SavedPlaylist: Codable {
    var ids: Set<String> = []
    var albums: [SavedAlbum] = []
    /// The exact list the last successful write should have left.
    var expected: [PlaylistTrack] = []
    /// Every track ever put in the playlist, for the library check.
    var used: [PlaylistTrack] = []
    /// Songs in the library before the playlist was made.
    var librarySongs: Int?
}

struct SavedAlbum: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var artist: String
    var count: Int
    var choice: AlbumChoice { AlbumChoice(id: id, title: title, artist: artist, count: count) }
}

@MainActor
final class PlaylistModel: ObservableObject {
    @Published private(set) var saved = SavedPlaylist()
    @Published private(set) var busy: String?
    @Published private(set) var problem: String?
    @Published private(set) var results: [String] = []
    @Published private(set) var candidate: Playlist?
    @Published private(set) var candidateText = ""
    private var canSave = true
    private let log = LogStore.shared

    init() {
        do {
            let url = try appFile("playlist.json")
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            saved = try JSONDecoder().decode(SavedPlaylist.self, from: Data(contentsOf: url))
        } catch {
            canSave = false
            problem = "Could not read the saved playlist details: \(errorText(error))"
        }
    }

    // MARK: Actions

    func create() async {
        await run("Create playlist") {
            let songs = await Self.songCount()
            let made = try await PlaylistGuard.create()
            var fresh = SavedPlaylist()
            fresh.ids = PlaylistGuard.ids(made)
            fresh.librarySongs = songs
            try self.keep(fresh)
            self.log.add("playlist", "Created, library has \(songs) songs", PlaylistGuard.json(made))
            await self.compare("after creating")
        }
    }

    func add(_ choice: AlbumChoice, append: Bool) async {
        await run("Add \(choice.title) with \(append ? "add" : "edit")") {
            guard !self.saved.albums.contains(where: { $0.id == choice.id }) else {
                throw ProbeError("That album is already in the list")
            }
            let album = SavedAlbum(id: choice.id, title: choice.title, artist: choice.artist, count: choice.count)
            if append {
                let loaded = try await self.load(album)
                let made = try await PlaylistGuard.append(savedIDs: self.saved.ids, album: loaded.album)
                try self.wrote(made, albums: self.saved.albums + [album], expected: self.saved.expected + loaded.expected)
            } else {
                try await self.rebuild(self.saved.albums + [album])
            }
        }
    }

    func remove(_ album: SavedAlbum) async {
        await run("Remove \(album.title) with edit") {
            try await self.rebuild(self.saved.albums.filter { $0.id != album.id })
        }
    }

    func reverse() async {
        await run("Reverse album order with edit") { try await self.rebuild(self.saved.albums.reversed()) }
    }

    func empty() async {
        await run("Empty with edit") { try await self.rebuild([]) }
    }

    func testOwnership() async {
        await run("Rewrite description") {
            let made = try await PlaylistGuard.rewriteDescription(savedIDs: self.saved.ids)
            self.log.add("playlist", "Description edit accepted", PlaylistGuard.json(made))
            self.results = ["iOS accepted the edit"]
        }
    }

    /// Looks for our playlist by name and marker. Changes nothing; the user confirms before it is used.
    func find() async {
        await run("Find playlist") {
            self.candidate = nil
            let found = try await PlaylistGuard.named()
            self.log.add("playlist", "Found \(found.count) with our name", .array(found.map(PlaylistGuard.json)))
            switch mayAdopt(found: found.map(PlaylistGuard.facts)) {
            case .refused(let why): throw ProbeError(why)
            case .allowed(let i):
                let tracks = try await PlaylistGuard.entries(found[i])
                self.candidateText = "\(found[i].name)\n\(tracks.count) tracks"
                    + (tracks.first.map { ", first: \($0.title) by \($0.artist)" } ?? "")
                    + "\nID \(found[i].id.rawValue)"
                self.candidate = found[i]
            }
        }
    }

    func adopt() async {
        guard let candidate else { return }
        await run("Use found playlist") {
            var fresh = self.saved
            fresh.ids = PlaylistGuard.ids(candidate)
            fresh.albums = []
            fresh.expected = try await PlaylistGuard.entries(candidate)
            try self.keep(fresh)
            self.candidate = nil
            self.log.add("playlist", "Using the found playlist, confirmed on screen", PlaylistGuard.json(candidate))
        }
    }

    func compareNow() async {
        await run("Compare") { await self.compare("by hand") }
    }

    /// Compares with Apple's server, which is what the iPad and Mac sync from.
    func compareServer() async {
        await run("Compare with server") {
            let playlist = try await PlaylistGuard.verified(savedIDs: self.saved.ids)
            guard let id = PlaylistGuard.ids(playlist).first(where: { $0.hasPrefix("p.") }) else {
                throw ProbeError("The playlist has no p.… ID yet, so the server may not have it. IDs: \(PlaylistGuard.ids(playlist).sorted())")
            }
            let server = try await AppleMusicAPI.playlist(id: id)
            let tracks = server.tracks.map {
                PlaylistTrack(ids: [$0.id], catalogID: $0.playParamsCatalogID ?? $0.relationshipCatalogID, isrc: $0.isrc,
                              title: $0.title, artist: "", duration: $0.duration)
            }
            self.report("Server", tracks, "by hand", ["attributes": server.attributes])
        }
    }

    /// Are all songs ever used still in the library, and is its size unchanged?
    func checkLibrary() async {
        await run("Library check") {
            var missing: [PlaylistTrack] = []
            for (album, tracks) in Dictionary(grouping: self.saved.used, by: { $0.albumID ?? "" }) {
                let here = Set(try await MediaPlayerLibrary.tracks(albumID: album).map(\.persistentID))
                missing += tracks.filter { here.isDisjoint(with: $0.ids) }
            }
            let songs = await Self.songCount()
            self.results = [
                "\(self.saved.used.count - missing.count) of \(self.saved.used.count) used songs are in the library",
                "Library: \(songs) songs, \(self.saved.librarySongs.map(String.init) ?? "unknown") before the playlist",
            ] + (missing.isEmpty ? [] : ["If you are offline, songs that aren't downloaded look missing."])
            self.log.add("library", self.results.joined(separator: "; "), .object(["missing": .array(missing.map(\.json))]))
        }
    }

    // MARK: Parts

    private func load(_ album: SavedAlbum) async throws -> (album: Album, tracks: [Track], expected: [PlaylistTrack]) {
        let loaded = try await MusicKitLibrary.load(album.choice)
        // Offline, the library can look smaller. Never build a playlist from part of an album.
        guard loaded.tracks.count == album.count else {
            throw ProbeError("Stopped, nothing was changed. \(album.title) shows \(loaded.tracks.count) tracks instead of \(album.count). Are you offline?")
        }
        let expected = loaded.tracks.map { track in
            let p = MusicKitLibrary.json(track.playParameters)
            let ids = [track.id.rawValue, p["musicKit_libraryID"].text, p["musicKit_persistentID"].text]
            return PlaylistTrack(ids: Array(Set(ids.compactMap { $0 })).sorted(), catalogID: MusicKitLibrary.catalogID(p),
                                 isrc: track.isrc, title: track.title, artist: track.artistName,
                                 duration: track.duration, albumID: album.id)
        }
        return (loaded.album, loaded.tracks, expected)
    }

    private func rebuild(_ albums: [SavedAlbum]) async throws {
        var tracks: [Track] = []
        var expected: [PlaylistTrack] = []
        for album in albums {
            let loaded = try await load(album)
            tracks += loaded.tracks
            expected += loaded.expected
        }
        let made = try await PlaylistGuard.rebuild(savedIDs: saved.ids, tracks: tracks)
        try wrote(made, albums: albums, expected: expected)
    }

    private func wrote(_ playlist: Playlist, albums: [SavedAlbum], expected: [PlaylistTrack]) throws {
        var next = saved
        // Apple can report a new ID after a sync. Only the playlist this edit returned may add one.
        if playlist.name == ProbePlaylist.name { next.ids.formUnion(PlaylistGuard.ids(playlist)) }
        next.albums = albums
        next.expected = expected
        let known = Set(next.used.flatMap(\.ids))
        next.used += expected.filter { known.isDisjoint(with: $0.ids) }
        log.add("playlist", "Write accepted: \(albums.map(\.title)), \(expected.count) tracks expected", PlaylistGuard.json(playlist))
        try keep(next)
    }

    private func keep(_ next: SavedPlaylist) throws {
        saved = next
        guard canSave else { throw ProbeError("The change was made, but its details can't be saved") }
        try JSONEncoder().encode(next).write(to: try appFile("playlist.json"), options: .atomic)
    }

    private func compare(_ when: String) async {
        results = []
        do {
            let playlist = try await PlaylistGuard.verified(savedIDs: saved.ids)
            report("MusicKit", try await PlaylistGuard.entries(playlist), when, ["playlist": PlaylistGuard.json(playlist)])
        } catch {
            results.append("MusicKit: \(errorText(error))")
            log.add("Compare with MusicKit", error: error)
        }
        do { report("MediaPlayer", try await PlaylistGuard.mediaPlayerTracks(), when, [:]) } catch {
            results.append("MediaPlayer: \(errorText(error))")
            log.add("Compare with MediaPlayer", error: error)
        }
    }

    private func report(_ source: String, _ actual: [PlaylistTrack], _ when: String, _ extra: [String: JSONValue]) {
        let expected = saved.expected
        let verdict = comparePlaylist(expected: expected, actual: actual)
        var text = "\(source): \(verdict.text)"
        if let at = verdict.firstDifference {
            func title(_ list: [PlaylistTrack]) -> String { at <= list.count ? list[at - 1].title : "nothing" }
            text += "\nAt \(at): expected \(title(expected)), found \(title(actual))"
        }
        results.append(text)
        var values = extra
        values["expected"] = .array(expected.map(\.json))
        values["actual"] = .array(actual.map(\.json))
        values["missing"] = .array(verdict.missing.map { expected[$0].json })
        values["extra"] = .array(verdict.extra.map { actual[$0].json })
        log.add("playlist", "Compare \(when). \(text)", .object(values))
    }

    /// Logs the start as well, so an action that hangs or crashes still leaves a trace. After a failed write the
    /// playlist is compared with the old list, to show whether anything changed.
    private func run(_ what: String, _ work: @escaping () async throws -> Void) async {
        guard busy == nil else { return }
        busy = what
        problem = nil
        results = []
        let start = Date()
        log.add("playlist", "Started: \(what)")
        let writes = ["Add", "Remove", "Reverse", "Empty"].contains { what.hasPrefix($0) }
        do {
            try await work()
            let took = Int(Date().timeIntervalSince(start) * 1000)
            log.add("playlist", "Finished: \(what), \(took) ms")
        } catch {
            problem = "\(what) failed\n\(errorText(error))"
            log.add(what, error: error)
        }
        if writes { await compare("after: \(what)") }
        busy = nil
    }

    private static func songCount() async -> Int {
        await Task.detached { MPMediaQuery.songs().items?.count ?? 0 }.value
    }
}

struct PlaylistScreen: View {
    @StateObject private var model = PlaylistModel()
    @ObservedObject private var access = Access.shared
    @ObservedObject private var log = LogStore.shared
    @State private var picking = false
    @State private var append = false
    @State private var askAdopt = false

    var body: some View {
        NavigationStack {
            List {
                if let text = log.problem { ErrorText(text) }
                if !access.granted {
                    Text("Allow access on the Counts tab first.")
                } else {
                    resultSection
                    if model.saved.ids.isEmpty { setupSection } else { editSection; checkSection; setupSection }
                }
            }
            .navigationTitle("Playlist")
            .sheet(isPresented: $picking) {
                AlbumPicker { choice in
                    picking = false
                    Task { await model.add(choice, append: append) }
                }
            }
            .confirmationDialog("Use this playlist? Later edits replace its contents.\n\n\(model.candidateText)",
                                isPresented: $askAdopt, titleVisibility: .visible) {
                Button("Use it") { Task { await model.adopt() } }
            }
        }
    }

    private var resultSection: some View {
        Section {
            if let busy = model.busy { HStack { ProgressView(); Text(busy) } }
            if let text = model.problem { ErrorText(text) }
            ForEach(model.results, id: \.self) { Text($0).font(.footnote).textSelection(.enabled) }
            if model.busy == nil && model.problem == nil && model.results.isEmpty {
                Text("Only \"\(ProbePlaylist.name)\" is ever edited.").font(.footnote)
            }
        }
    }

    private var editSection: some View {
        Section("Albums, in order") {
            ForEach(model.saved.albums) { album in
                HStack {
                    VStack(alignment: .leading) {
                        Text(album.title)
                        Text("\(album.count) tracks").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove", role: .destructive) { Task { await model.remove(album) } }.buttonStyle(.borderless)
                }
            }
            Picker("Add with", selection: $append) {
                Text("edit (rebuild)").tag(false)
                Text("add (append)").tag(true)
            }
            Button("Add album") { picking = true }
            Button("Reverse album order") { Task { await model.reverse() } }.disabled(model.saved.albums.count < 2)
            Button("Empty playlist", role: .destructive) { Task { await model.empty() } }
        }
        .disabled(model.busy != nil)
    }

    private var checkSection: some View {
        Section("Checks") {
            Button("Compare") { Task { await model.compareNow() } }
            Button("Compare with Apple's server") { Task { await model.compareServer() } }
            Button("Library check") { Task { await model.checkLibrary() } }
            Button("Test ownership (rewrites the description)") { Task { await model.testOwnership() } }
            Text("Expected: \(model.saved.expected.count) tracks\nID \(model.saved.ids.sorted().joined(separator: "\n"))")
                .font(.caption.monospaced()).textSelection(.enabled)
        }
        .disabled(model.busy != nil)
    }

    private var setupSection: some View {
        Section("Create or find") {
            Button("Create playlist") { Task { await model.create() } }
            Button("Find after reinstall") {
                Task {
                    await model.find()
                    askAdopt = model.candidate != nil
                }
            }
        }
        .disabled(model.busy != nil)
    }
}
