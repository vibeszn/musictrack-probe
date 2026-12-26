import MediaPlayer
import SwiftUI

@MainActor
final class CountsModel: ObservableObject {
    @Published private(set) var album: AlbumChoice?
    @Published private(set) var rows: [TrackRow] = []
    @Published private(set) var unmatched: [MKReading] = []
    @Published private(set) var musicKitError: String?
    @Published private(set) var problem: String?
    @Published private(set) var status = ""
    @Published private(set) var apiIDs: [String: String] = [:]     // persistentID → "i.… (rule)"
    @Published private(set) var idSummary: [String] = []
    @Published private(set) var busy: String?

    private let log = LogStore.shared

    func choose(_ choice: AlbumChoice) async {
        album = choice
        rows = []
        unmatched = []
        apiIDs = [:]
        idSummary = []
        await run("Reading album") {
            let detail = try await self.read(choice)
            self.log.add("album", "Read \(choice.title): \(self.status)", detail)
        }
    }

    func snapshot(label: String, autoMix: Bool) async {
        guard let album else { return }
        await run("Taking snapshot") {
            _ = try await self.read(album)
            let shot = Snapshot(date: Date(), label: label, autoMix: autoMix, albumID: album.id, albumTitle: album.title,
                                appBuild: DeviceInfo.appBuild, systemBuild: DeviceInfo.systemBuild,
                                libraryModified: MPMediaLibrary.default().lastModifiedDate, rows: self.rows,
                                musicKitError: self.musicKitError, unmatchedMusicKit: self.unmatched)
            SnapshotStore.shared.add(shot)
            self.status = "Snapshot saved: \(label)"
            self.log.add("snapshot", "\(label) · \(album.title)", .object([
                "snapshotID": .string(shot.id.uuidString), "autoMixSetByHand": .bool(autoMix),
                "musicKitError": .of(self.musicKitError), "storageProblem": .of(SnapshotStore.shared.problem),
            ]))
        }
    }

    /// Reads all three sources and logs every ID, and how each track matched.
    func readIDs() async {
        guard let album else { return }
        await run("Reading Apple Music API IDs") {
            _ = try await self.read(album)
            let mkTracks = self.rows.compactMap(\.mk) + self.unmatched
            self.log.add("ids", "Asking Apple for \(mkTracks.count) songs of \(album.title)")
            let api = try await AppleMusicAPI.read(songIDs: mkTracks.map(\.id))
            let apiKeys = api.tracks.map(\.matchKey)
            let fromMP = matchTracks(self.rows.map(\.mp.matchKey), apiKeys)
            let fromMK = matchTracks(mkTracks.map(\.matchKey), apiKeys)

            self.apiIDs = [:]
            for (row, match) in zip(self.rows, fromMP) {
                self.apiIDs[row.mp.persistentID] = match.map { "\(api.tracks[$0.index].id) (by \($0.rule))" } ?? "no match"
            }
            func rules(_ all: [Match?]) -> String {
                Dictionary(grouping: all, by: { $0?.rule ?? "no match" }).map { "\($0.value.count) by \($0.key)" }
                    .sorted().joined(separator: ", ")
            }
            self.idSummary = [
                "API albums: " + api.albums.items.map {
                    "\($0["id"].text ?? "?"), catalog \($0["catalogID"].text ?? "none")"
                }.joined(separator: "; "),
                "Tracks: MediaPlayer \(self.rows.count), MusicKit \(mkTracks.count), API \(api.tracks.count)",
                "Catalog ID: MediaPlayer \(self.rows.filter { $0.mp.catalogID != nil }.count), "
                    + "MusicKit \(mkTracks.filter { $0.catalogID != nil }.count), "
                    + "API playParams \(api.tracks.filter { $0.playParamsCatalogID != nil }.count), "
                    + "API catalog link \(api.tracks.filter { $0.relationshipCatalogID != nil }.count)",
                "MediaPlayer → API: \(rules(fromMP))",
                "MusicKit → API: \(rules(fromMK))",
            ]
            self.status = "IDs read"
            func pairs(_ ids: [String], _ matches: [Match?]) -> JSONValue {
                .array(zip(ids, matches).map { id, match in
                    .object(["from": .string(id), "api": .of(match.map { api.tracks[$0.index].id }),
                             "matchedBy": .of(match?.rule)])
                })
            }
            self.log.add("ids", "IDs for \(album.title)\n" + self.idSummary.joined(separator: "\n"), .object([
                "albumPersistentID": .string(album.id), "apiAlbums": api.albums,
                "apiTracks": .array(api.tracks.map(\.json)),
                "tracks": .array(self.rows.map(\.json)), "unmatchedMusicKit": .array(self.unmatched.map(\.json)),
                "musicKitError": .of(self.musicKitError),
                "mediaPlayerToAPI": pairs(self.rows.map(\.mp.persistentID), fromMP),
                "musicKitToAPI": pairs(mkTracks.map(\.id), fromMK),
            ]))
        }
    }

    /// Reads MediaPlayer and MusicKit. A MusicKit failure is kept as a result, so MediaPlayer's values still count.
    private func read(_ choice: AlbumChoice) async throws -> JSONValue {
        let mp = try await MediaPlayerLibrary.tracks(albumID: choice.id)
        guard !mp.isEmpty else { throw ProbeError("MediaPlayer found no tracks for album \(choice.id)") }
        var detail: [String: JSONValue] = [
            "albumPersistentID": .string(choice.id), "title": .string(choice.title), "artist": .string(choice.artist),
        ]
        do {
            let mk = try await MusicKitLibrary.read(choice)
            let matches = matchTracks(mp.map(\.matchKey), mk.tracks.map(\.matchKey))
            rows = zip(mp, matches).map { TrackRow(mp: $0, mk: $1.map { mk.tracks[$0.index] }, rule: $1?.rule) }
            let used = Set(matches.compactMap { $0?.index })
            unmatched = mk.tracks.indices.filter { !used.contains($0) }.map { mk.tracks[$0] }
            musicKitError = mk.songRequestError.map { "Song request: \($0)" }
            detail["musicKitAlbum"] = mk.album.json
            detail["musicKitAlbumCatalogID"] = .of(mk.albumCatalogID)
            detail["musicKitCandidates"] = .array(mk.candidates.map(\.json))
        } catch {
            rows = mp.map { TrackRow(mp: $0, mk: nil, rule: nil) }
            unmatched = []
            musicKitError = errorText(error)
            log.add("MusicKit read of \(choice.title)", error: error)
        }
        let catalog = mp.filter { $0.catalogID != nil }.count
        status = "\(mp.count) tracks, \(rows.filter { $0.mk != nil }.count) matched in MusicKit, \(catalog) with a catalog ID in MediaPlayer"
        detail["tracks"] = .array(rows.map(\.json))
        detail["unmatchedMusicKit"] = .array(unmatched.map(\.json))
        detail["musicKitError"] = .of(musicKitError)
        return .object(detail)
    }

    private func run(_ what: String, _ work: @escaping () async throws -> Void) async {
        guard busy == nil else { return }
        busy = what
        problem = nil
        status = ""
        do { try await work() } catch {
            problem = "\(what) failed\n\(errorText(error))"
            log.add(what, error: error)
        }
        busy = nil
    }
}

struct CountsScreen: View {
    @StateObject private var model = CountsModel()
    @ObservedObject private var access = Access.shared
    @ObservedObject private var log = LogStore.shared
    @ObservedObject private var snapshots = SnapshotStore.shared
    @Environment(\.scenePhase) private var phase

    @AppStorage("autoMix") private var autoMix = true
    @AppStorage("test") private var test = Self.tests[0]
    @AppStorage("moment") private var moment = Self.moments[0]
    @State private var picking = false

    static let tests = [
        "1 Full play, AutoMix on", "2 Full play, AutoMix off", "3 Skip after 5 s", "4 Skip 10 s before the end",
        "5 Full play twice", "6 Airplane Mode play", "7 Play on Mac or iPad", "8a Full play, AT&T Park",
        "8b Skip after 5 s, AT&T Park", "Other",
    ]
    static let moments = ["Before", "After", "Later"]

    private var autoMixWarning: String? {
        if test == Self.tests[0] && !autoMix { return "Test 1 needs AutoMix on." }
        if test == Self.tests[1] && autoMix { return "Test 2 needs AutoMix off." }
        return nil
    }

    var body: some View {
        NavigationStack {
            List {
                if let text = log.problem { ErrorText(text) }
                if let text = snapshots.problem { ErrorText(text) }
                if !access.granted { accessSection } else { albumSection }
                if model.album != nil && access.granted {
                    testSection
                    idSection
                    trackSection
                }
            }
            .navigationTitle("Counts")
            .sheet(isPresented: $picking) {
                AlbumPicker { choice in
                    picking = false
                    Task { await model.choose(choice) }
                }
            }
            .onChange(of: phase) { if phase == .active { access.refresh() } }
        }
    }

    private var accessSection: some View {
        Section("Permission") {
            LabeledContent("MusicKit", value: access.musicKit.rawValue)
            LabeledContent("MediaPlayer", value: access.mediaPlayerText)
            Button("Allow access") { Task { await access.request() } }
            Text("If nothing appears, turn it on in Settings → Privacy & Security → Media & Apple Music.").font(.footnote)
        }
    }

    private var albumSection: some View {
        Section {
            Button(model.album == nil ? "Choose an album" : "Choose another album") { picking = true }
                .disabled(model.busy != nil)
            if let album = model.album {
                VStack(alignment: .leading) {
                    Text(album.title).font(.headline)
                    Text(album.artist).font(.subheadline)
                }
            }
            if let busy = model.busy { HStack { ProgressView(); Text(busy) } }
            if !model.status.isEmpty { Text(model.status).font(.footnote) }
            if let text = model.problem { ErrorText(text) }
            if let text = model.musicKitError { ErrorText("MusicKit: \(text)") }
        }
    }

    private var testSection: some View {
        Section("Test") {
            Picker("Test", selection: $test) { ForEach(Self.tests, id: \.self) { Text($0) } }
            Picker("When", selection: $moment) { ForEach(Self.moments, id: \.self) { Text($0) } }
                .pickerStyle(.segmented)
            Toggle("AutoMix is on in Settings", isOn: $autoMix)
            if let autoMixWarning { ErrorText(autoMixWarning) }
            Button("Take snapshot") {
                Task { await model.snapshot(label: "\(moment) · \(test)", autoMix: autoMix) }
            }
            .disabled(model.busy != nil)
            if let album = model.album {
                NavigationLink("Compare snapshots (\(snapshots.all.filter { $0.albumID == album.id }.count))") {
                    CompareScreen(albumID: album.id)
                }
            }
        }
    }

    private var idSection: some View {
        Section("Apple Music API IDs") {
            Button("Read IDs") { Task { await model.readIDs() } }.disabled(model.busy != nil)
            ForEach(model.idSummary, id: \.self) { Text($0).font(.footnote).textSelection(.enabled) }
        }
    }

    @ViewBuilder private var trackSection: some View {
        Section("Tracks") {
            ForEach(model.rows, id: \.mp.persistentID) { row in
                DisclosureGroup { ids(row) } label: { counts(row) }
            }
        }
        if !model.unmatched.isEmpty {
            Section("Only in MusicKit") {
                ForEach(model.unmatched, id: \.id) { track in
                    Text("\(track.title)\n\(musicKit(track))\nid \(track.id)").font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func counts(_ row: TrackRow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(row.mp.disc)-\(row.mp.track) \(row.mp.title)").font(.subheadline)
            Text("MP: plays \(row.mp.playCount), skips \(row.mp.skipCount), last \(show(row.mp.lastPlayed))")
            Text("MK: " + (row.mk.map(musicKit) ?? "no match"))
        }
        .font(.caption.monospaced())
    }

    /// The two MusicKit routes, shown separately only when they disagree.
    private func musicKit(_ t: MKReading) -> String {
        let album = "plays \(show(t.albumPlayCount)), last \(show(t.albumLastPlayed))"
        guard t.foundAsSong else { return album + " (song request: not found)" }
        let song = "plays \(show(t.songPlayCount)), last \(show(t.songLastPlayed))"
        return album == song ? album : "album \(album); song \(song)"
    }

    private func ids(_ row: TrackRow) -> some View {
        Text("""
            persistentID     \(row.mp.persistentID)
            playbackStoreID  \(row.mp.storeID.isEmpty ? "(empty)" : row.mp.storeID)
            MusicKit ID      \(row.mk?.id ?? "no match")
            catalog ID       \(row.mk?.catalogID ?? "nil")
            ISRC             \(row.mk?.isrc ?? "nil")
            matched by       \(row.rule ?? "none")
            API ID           \(model.apiIDs[row.mp.persistentID] ?? "not read yet")
            """)
            .font(.caption2.monospaced())
            .textSelection(.enabled)
    }
}

struct AlbumPicker: View {
    let onPick: (AlbumChoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var albums: [AlbumChoice]?
    @State private var search = ""

    private let shortcuts = ["Pimp a Butterfly", "Hybrid Theory", "AT&T Park"]
    private var shown: [AlbumChoice] {
        let all = albums ?? []
        let wanted = plain(search)
        return wanted.isEmpty ? all : all.filter { plain($0.title + " " + $0.artist).contains(wanted) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Test albums") {
                    ForEach(shortcuts, id: \.self) { name in Button("Search \"\(name)\"") { search = name } }
                }
                if albums == nil {
                    HStack { ProgressView(); Text("Reading library") }
                } else {
                    Section("\(shown.count) albums") {
                        ForEach(shown) { album in
                            Button { onPick(album) } label: {
                                VStack(alignment: .leading) {
                                    Text(album.title)
                                    Text("\(album.artist) · \(album.count) tracks").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("Albums")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { albums = await MediaPlayerLibrary.albums() }
        }
    }
}
