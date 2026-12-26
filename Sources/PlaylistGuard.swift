import Foundation
import MediaPlayer
import MusicKit

/// The only file that changes the music library; the check job fails if another file tries.
/// Every edit goes through `verified`, which reads the library again and applies `mayEdit` first.
enum PlaylistGuard {

    // MARK: Reading

    /// Playlists with exactly our name. The filter may be looser than that, so the name is checked again.
    static func named() async throws -> [Playlist] {
        var request = MusicLibraryRequest<Playlist>()
        request.filter(matching: \.name, equalTo: ProbePlaylist.name)
        return Array(try await request.response().items).filter { $0.name == ProbePlaylist.name }
    }

    static func ids(_ playlist: Playlist) -> Set<String> {
        let p = MusicKitLibrary.json(playlist.playParameters)
        return Set([playlist.id.rawValue, p["id"].text, p["musicKit_libraryID"].text, p["musicKit_persistentID"].text]
            .compactMap { $0 }.filter { !$0.isEmpty && $0 != "0" })
    }

    static func facts(_ playlist: Playlist) -> PlaylistFacts {
        let text = [playlist.standardDescription, playlist.shortDescription].compactMap { $0 }.joined(separator: " ")
        return PlaylistFacts(ids: ids(playlist), name: playlist.name, hasMarker: text.contains(ProbePlaylist.marker))
    }

    static func json(_ playlist: Playlist) -> JSONValue {
        .object(["id": .string(playlist.id.rawValue), "name": .string(playlist.name),
                 "standardDescription": .of(playlist.standardDescription),
                 "shortDescription": .of(playlist.shortDescription), "curatorName": .of(playlist.curatorName),
                 "kind": .of(playlist.kind.map { String(describing: $0) }),
                 "lastModified": .of(playlist.lastModifiedDate), "added": .of(playlist.libraryAddedDate),
                 "playParameters": MusicKitLibrary.json(playlist.playParameters)])
    }

    /// Our playlist, read again from the library, or an error that says why it may not be edited.
    static func verified(savedIDs: Set<String>) async throws -> Playlist {
        let found = try await named()
        switch mayEdit(savedIDs: savedIDs, found: found.map(facts)) {
        case .allowed(let i): return found[i]
        case .refused(let why): throw ProbeError("Refused, nothing was changed. \(why)")
        }
    }

    static func entries(_ playlist: Playlist) async throws -> [PlaylistTrack] {
        let full = try await playlist.with([.entries], preferredSource: .library)
        guard var batch = full.entries else { throw ProbeError("MusicKit returned the playlist without entries") }
        var all = Array(batch)
        while batch.hasNextBatch, let next = try await batch.nextBatch() {
            all += Array(next)
            batch = next
        }
        return all.map { entry in
            let p = MusicKitLibrary.json(entry.item?.playParameters ?? entry.playParameters)
            let ids = [entry.item?.id.rawValue, p["id"].text, p["musicKit_libraryID"].text, p["musicKit_persistentID"].text]
            return PlaylistTrack(ids: Array(Set(ids.compactMap { $0 })).sorted(), catalogID: MusicKitLibrary.catalogID(p),
                                 isrc: entry.isrc, title: entry.title, artist: entry.artistName, duration: entry.duration)
        }
    }

    /// The same playlist as MediaPlayer sees it. Read only: nothing here may call MPMediaPlaylist's add methods.
    static func mediaPlayerTracks() async throws -> [PlaylistTrack] {
        let lists = await Task.detached { () -> [[PlaylistTrack]] in
            (MPMediaQuery.playlists().collections ?? [])
                .filter { ($0.value(forProperty: MPMediaPlaylistPropertyName) as? String) == ProbePlaylist.name }
                .map { list in
                    list.items.map { item in
                        PlaylistTrack(ids: [String(item.persistentID)],
                                      catalogID: ["", "0"].contains(item.playbackStoreID) ? nil : item.playbackStoreID,
                                      isrc: nil, title: item.title ?? "", artist: item.artist ?? "",
                                      duration: item.playbackDuration)
                    }
                }
        }.value
        guard lists.count == 1 else { throw ProbeError("MediaPlayer sees \(lists.count) playlists with our name") }
        return lists[0]
    }

    // MARK: Writing

    static func create() async throws -> Playlist {
        if case .refused(let why) = mayCreate(found: try await named().map(facts)) {
            throw ProbeError("Refused, nothing was created. \(why)")
        }
        return try await MusicLibrary.shared.createPlaylist(name: ProbePlaylist.name, description: ProbePlaylist.description)
    }

    /// Replaces the whole list. This is how a companion would sync.
    static func rebuild(savedIDs: Set<String>, tracks: [Track]) async throws -> Playlist {
        let playlist = try await verified(savedIDs: savedIDs)
        return try await MusicLibrary.shared.edit(playlist, items: tracks)
    }

    /// Adds one album to the end with the other call, for comparison.
    static func append(savedIDs: Set<String>, album: Album) async throws -> Playlist {
        let playlist = try await verified(savedIDs: savedIDs)
        return try await MusicLibrary.shared.add(album, to: playlist)
    }

    /// Writes our own description again: the smallest edit that shows whether iOS still sees us as the creator.
    static func rewriteDescription(savedIDs: Set<String>) async throws -> Playlist {
        let playlist = try await verified(savedIDs: savedIDs)
        return try await MusicLibrary.shared.edit(playlist, description: ProbePlaylist.description)
    }
}
