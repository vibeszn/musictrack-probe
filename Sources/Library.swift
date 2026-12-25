import Foundation
import MediaPlayer
import MusicKit

struct AlbumChoice: Identifiable, Hashable {
    var id: String               // MediaPlayer albumPersistentID
    var title: String
    var artist: String
    var count: Int
}

struct ProbeError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - MediaPlayer

enum MediaPlayerLibrary {
    /// Every album in the library. Slow with a large library, so it runs off the main thread.
    static func albums() async -> [AlbumChoice] {
        await Task.detached {
            (MPMediaQuery.albums().collections ?? []).compactMap { album in
                guard let item = album.representativeItem else { return nil }
                return AlbumChoice(id: String(item.albumPersistentID), title: item.albumTitle ?? "(no title)",
                                   artist: item.albumArtist ?? item.artist ?? "(no artist)", count: album.count)
            }
        }.value
    }

    /// Reads the album again each time, so counts aren't left over from an earlier read.
    static func tracks(albumID: String) async throws -> [MPReading] {
        guard let id = UInt64(albumID) else { throw ProbeError("Bad album ID \(albumID)") }
        return await Task.detached {
            let query = MPMediaQuery.songs()
            query.addFilterPredicate(MPMediaPropertyPredicate(value: NSNumber(value: id),
                                                              forProperty: MPMediaItemPropertyAlbumPersistentID))
            return (query.items ?? []).map { item in
                MPReading(persistentID: String(item.persistentID), storeID: item.playbackStoreID,
                          title: item.title ?? "", artist: item.artist ?? "", disc: item.discNumber,
                          track: item.albumTrackNumber, duration: item.playbackDuration, playCount: item.playCount,
                          skipCount: item.skipCount, lastPlayed: item.lastPlayedDate, isCloudItem: item.isCloudItem)
            }
            .sorted { ($0.disc, $0.track) < ($1.disc, $1.track) }
        }.value
    }
}

// MARK: - Choosing the same album elsewhere

struct AlbumCandidate {
    var id: String
    var title: String
    var artist: String
    var count: Int?

    var json: JSONValue {
        .object(["id": .string(id), "title": .string(title), "artist": .string(artist), "trackCount": .of(count)])
    }
}

/// The candidate with the same title, preferring the same artist and then the closest track count.
func bestCandidate(_ all: [AlbumCandidate], for album: AlbumChoice) -> Int? {
    all.indices.filter { plain(all[$0].title) == plain(album.title) }.min { a, b in
        func score(_ i: Int) -> (Int, Int) {
            (plain(all[i].artist) == plain(album.artist) ? 0 : 1, abs((all[i].count ?? 0) - album.count))
        }
        return score(a) < score(b)
    }
}

// MARK: - MusicKit library

enum MusicKitLibrary {
    struct Result {
        var album: AlbumCandidate
        var albumCatalogID: String?
        var candidates: [AlbumCandidate]
        var tracks: [MKReading]
        /// Set when the extra song request failed. The album readings are still good.
        var songRequestError: String?
    }

    static func read(_ album: AlbumChoice) async throws -> Result {
        let found = try await albums(like: album)
        let candidates = found.map {
            AlbumCandidate(id: $0.id.rawValue, title: $0.title, artist: $0.artistName, count: $0.trackCount)
        }
        guard let best = bestCandidate(candidates, for: album) else {
            throw ProbeError("MusicKit found no library album called \"\(album.title)\". Candidates: \(candidates.map(\.title))")
        }
        let full = try await found[best].with([.tracks], preferredSource: .library)
        guard var batch = full.tracks else { throw ProbeError("MusicKit returned the album without tracks") }
        var tracks = Array(batch)
        while batch.hasNextBatch, let next = try await batch.nextBatch() {
            tracks += Array(next)
            batch = next
        }

        var songs: [MusicItemID: Song] = [:]
        var songRequestError: String?
        do {
            var request = MusicLibraryRequest<Song>()
            request.filter(matching: \.id, memberOf: tracks.map(\.id))
            for song in try await request.response().items { songs[song.id] = song }
        } catch {
            songRequestError = errorText(error)
        }

        let readings = tracks.map { track -> MKReading in
            var kind = "song"
            if case .musicVideo = track { kind = "musicVideo" }
            let song = songs[track.id]
            let parameters = json(track.playParameters)
            return MKReading(id: track.id.rawValue, kind: kind, catalogID: catalogID(parameters),
                             isrc: track.isrc ?? song?.isrc, title: track.title, disc: track.discNumber,
                             track: track.trackNumber, duration: track.duration, playParameters: parameters,
                             albumPlayCount: track.playCount, albumLastPlayed: track.lastPlayedDate,
                             foundAsSong: song != nil, songPlayCount: song?.playCount,
                             songLastPlayed: song?.lastPlayedDate)
        }
        return Result(album: candidates[best], albumCatalogID: catalogID(json(found[best].playParameters)),
                      candidates: candidates, tracks: readings, songRequestError: songRequestError)
    }

    private static func albums(like album: AlbumChoice) async throws -> [Album] {
        var exact = MusicLibraryRequest<Album>()
        exact.filter(matching: \.title, equalTo: album.title)
        let found = Array(try await exact.response().items)
        if !found.isEmpty { return found }
        var search = MusicLibraryRequest<Album>()
        search.filter(text: album.title)
        return Array(try await search.response().items)
    }

    /// PlayParameters is opaque but can be encoded, which shows the catalog ID it carries.
    private static func json(_ parameters: PlayParameters?) -> JSONValue {
        guard let parameters else { return .null }
        do { return try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(parameters)) }
        catch { return .string("could not encode: \(error)") }
    }

    private static func catalogID(_ parameters: JSONValue) -> String? {
        if let id = parameters["catalogId"].text { return id }
        if parameters["isLibrary"] == .bool(false) { return parameters["id"].text }
        return nil
    }
}

// MARK: - Apple Music API

/// Reads the same album through MusicKit's own Apple Music API access, to get the IDs MusicTrack stores.
enum AppleMusicAPI {
    struct Result {
        var album: AlbumCandidate          // l.…
        var albumCatalogID: String?
        var albumRaw: JSONValue
        var foundBy: String
        var candidates: [AlbumCandidate]
        var tracks: [APIReading]
    }

    static func read(_ album: AlbumChoice) async throws -> Result {
        var candidates: [AlbumCandidate] = []
        var best: AlbumCandidate?
        var foundBy = ""
        let words = album.title.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        for term in [album.title, words.joined(separator: " ")] where best == nil {
            let page = try await get("/v1/me/library/search",
                                     ["term": term, "types": "library-albums", "limit": "25"])
            candidates = page["results"]["library-albums"]["data"].items.compactMap(candidate)
            if let i = bestCandidate(candidates, for: album) { best = candidates[i]; foundBy = "search \"\(term)\"" }
        }
        if best == nil {
            candidates = try await all("/v1/me/library/albums", ["limit": "100"]).compactMap(candidate)
            if let i = bestCandidate(candidates, for: album) { best = candidates[i]; foundBy = "full album list" }
            candidates = candidates.filter { plain($0.title) == plain(album.title) }
        }
        guard let best else {
            throw ProbeError("The Apple Music API has no library album called \"\(album.title)\" (searched, then read the full list)")
        }

        let raw = try await get("/v1/me/library/albums/\(best.id)", ["include": "catalog"])["data"].items.first ?? .null
        let tracks = try await all("/v1/me/library/albums/\(best.id)/tracks", ["include": "catalog", "limit": "100"])
        return Result(
            album: best,
            albumCatalogID: raw["attributes"]["playParams"]["catalogId"].text
                ?? raw["relationships"]["catalog"]["data"].items.first?["id"].text,
            albumRaw: .object(["id": raw["id"], "playParams": raw["attributes"]["playParams"],
                               "trackCount": raw["attributes"]["trackCount"],
                               "catalogID": .of(raw["relationships"]["catalog"]["data"].items.first?["id"].text)]),
            foundBy: foundBy, candidates: candidates, tracks: tracks.map(reading))
    }

    private static func candidate(_ v: JSONValue) -> AlbumCandidate? {
        guard let id = v["id"].text else { return nil }
        let a = v["attributes"]
        return AlbumCandidate(id: id, title: a["name"].text ?? "", artist: a["artistName"].text ?? "",
                              count: a["trackCount"].number.map { Int($0) })
    }

    private static func reading(_ v: JSONValue) -> APIReading {
        let a = v["attributes"]
        let catalog = v["relationships"]["catalog"]["data"].items.first
        return APIReading(id: v["id"].text ?? "", playParamsCatalogID: a["playParams"]["catalogId"].text,
                          relationshipCatalogID: catalog?["id"].text, isrc: catalog?["attributes"]["isrc"].text,
                          title: a["name"].text ?? "", disc: a["discNumber"].number.map { Int($0) },
                          track: a["trackNumber"].number.map { Int($0) },
                          duration: a["durationInMillis"].number.map { $0 / 1000 }, playParams: a["playParams"])
    }

    /// Follows "next" to the last page. The parameters are added again because "next" can leave some out.
    private static func all(_ path: String, _ query: [String: String]) async throws -> [JSONValue] {
        var result: [JSONValue] = []
        var next: String? = path
        while let page = next {
            let body = try await get(page, query)
            result += body["data"].items
            next = body["next"].text
        }
        return result
    }

    private static func get(_ path: String, _ query: [String: String]) async throws -> JSONValue {
        guard var parts = URLComponents(string: "https://api.music.apple.com" + path) else {
            throw ProbeError("Bad address \(path)")
        }
        var items = parts.queryItems ?? []
        for (name, value) in query.sorted(by: { $0.key < $1.key }) where !items.contains(where: { $0.name == name }) {
            items.append(URLQueryItem(name: name, value: value))
        }
        parts.queryItems = items
        guard let url = parts.url else { throw ProbeError("Bad address \(path)") }
        let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
        return try JSONDecoder().decode(JSONValue.self, from: response.data)
    }
}
