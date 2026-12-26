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

    /// The album's songs in track order, as items the player accepts.
    static func items(albumID: String) async throws -> [MPMediaItem] {
        guard let id = UInt64(albumID) else { throw ProbeError("Bad album ID \(albumID)") }
        return await Task.detached {
            let query = MPMediaQuery.songs()
            query.addFilterPredicate(MPMediaPropertyPredicate(value: NSNumber(value: id),
                                                              forProperty: MPMediaItemPropertyAlbumPersistentID))
            return (query.items ?? []).sorted { ($0.discNumber, $0.albumTrackNumber) < ($1.discNumber, $1.albumTrackNumber) }
        }.value
    }

    /// Reads the album again each time, so counts aren't left over from an earlier read.
    static func tracks(albumID: String) async throws -> [MPReading] {
        try await items(albumID: albumID).map { item in
            MPReading(persistentID: String(item.persistentID), storeID: item.playbackStoreID,
                      title: item.title ?? "", artist: item.artist ?? "", disc: item.discNumber,
                      track: item.albumTrackNumber, duration: item.playbackDuration, playCount: item.playCount,
                      skipCount: item.skipCount, lastPlayed: item.lastPlayedDate, isCloudItem: item.isCloudItem)
        }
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

    /// The album and its tracks, as MusicKit items that can be put in a playlist.
    static func load(_ album: AlbumChoice) async throws -> (album: Album, tracks: [Track], candidates: [AlbumCandidate], best: Int) {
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
        return (full, tracks, candidates, best)
    }

    static func read(_ album: AlbumChoice) async throws -> Result {
        let (item, tracks, candidates, best) = try await load(album)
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
        return Result(album: candidates[best], albumCatalogID: catalogID(json(item.playParameters)),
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
    static func json(_ parameters: PlayParameters?) -> JSONValue {
        guard let parameters else { return .null }
        do { return try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(parameters)) }
        catch { return .string("could not encode: \(error)") }
    }

    static func catalogID(_ parameters: JSONValue) -> String? {
        if let id = parameters["catalogId"].text { return id }
        if parameters["isLibrary"] == .bool(false) { return parameters["id"].text }
        return nil
    }
}

// MARK: - Apple Music API

/// Lets a slow call fail with a clear message instead of hanging. Never for library writes: one that is given
/// up on might still happen.
func withTimeout<T: Sendable>(_ seconds: Double, _ what: String,
                              _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        let once = Once(continuation)
        let task = Task {
            do { once.finish(.success(try await work())) } catch { once.finish(.failure(error)) }
        }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if once.finish(.failure(ProbeError("\(what) took longer than \(Int(seconds)) seconds"))) { task.cancel() }
        }
    }
}

private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }

    @discardableResult
    func finish(_ result: Swift.Result<T, Error>) -> Bool {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: result)
        return waiting != nil
    }
}

/// Read-only access to the Apple Music API with MusicKit's own token, to get the IDs MusicTrack stores.
enum AppleMusicAPI {
    struct Result {
        var albums: JSONValue              // each l.… album the songs belong to, with its catalog ID
        var tracks: [APIReading]
    }

    /// Asks for the songs by their i.… IDs. Searching by title hung on an album whose name search couldn't find.
    static func read(songIDs: [String]) async throws -> Result {
        guard !songIDs.isEmpty else { throw ProbeError("MusicKit gave no song IDs to ask for") }
        var songs: [JSONValue] = []
        for start in stride(from: 0, to: songIDs.count, by: 100) {
            let ids = songIDs[start..<min(start + 100, songIDs.count)].joined(separator: ",")
            songs += try await get("/v1/me/library/songs", ["ids": ids, "include": "catalog,albums"])["data"].items
        }
        let albumIDs = Set(songs.compactMap { $0["relationships"]["albums"]["data"].items.first?["id"].text })
        var albums: [JSONValue] = []
        for id in albumIDs.sorted() {
            let raw = try await get("/v1/me/library/albums/\(id)", ["include": "catalog"])["data"].items.first ?? .null
            albums.append(.object([
                "id": .string(id), "title": raw["attributes"]["name"], "trackCount": raw["attributes"]["trackCount"],
                "playParams": raw["attributes"]["playParams"],
                "catalogID": .of(raw["relationships"]["catalog"]["data"].items.first?["id"].text),
            ]))
        }
        return Result(albums: .array(albums), tracks: songs.map(reading))
    }

    /// What Apple's server holds for a playlist: the version other devices get.
    static func playlist(id: String) async throws -> (attributes: JSONValue, tracks: [APIReading]) {
        let raw = try await get("/v1/me/library/playlists/\(id)", [:])["data"].items.first ?? .null
        var tracks: [APIReading] = []
        var seen: Set<String> = []
        var next: String? = "/v1/me/library/playlists/\(id)/tracks"
        while let page = next {
            guard seen.insert(page).inserted else { throw ProbeError("The server repeated page \(page)") }
            let body = try await get(page, ["include": "catalog", "limit": "100"])
            tracks += body["data"].items.map(reading)
            next = body["next"].text
        }
        return (raw["attributes"], tracks)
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

    /// One GET, tried twice if the answer is empty. Each try is logged with its status, size and time.
    private static func get(_ path: String, _ query: [String: String]) async throws -> JSONValue {
        guard var parts = URLComponents(string: "https://api.music.apple.com" + path) else {
            throw ProbeError("Bad address \(path)")
        }
        var items = parts.queryItems ?? []
        for (name, value) in query.sorted(by: { $0.key < $1.key }) where !items.contains(where: { $0.name == name }) {
            items.append(URLQueryItem(name: name, value: value))
        }
        if !items.isEmpty { parts.queryItems = items }
        guard let url = parts.url else { throw ProbeError("Bad address \(path)") }
        for attempt in 1...2 {
            let start = Date()
            let response = try await withTimeout(30, "Apple Music API \(path)") {
                try await MusicDataRequest(urlRequest: URLRequest(url: url, timeoutInterval: 25)).response()
            }
            let status = response.urlResponse.statusCode
            let milliseconds = Int(Date().timeIntervalSince(start) * 1000)
            await LogStore.shared.add("api", "GET \(path): status \(status), \(response.data.count) bytes, \(milliseconds) ms, try \(attempt)")
            if !response.data.isEmpty { return try JSONDecoder().decode(JSONValue.self, from: response.data) }
            if attempt == 1 { try await Task.sleep(for: .seconds(2)) }
        }
        throw ProbeError("Apple Music API \(path) answered with no data twice")
    }
}
