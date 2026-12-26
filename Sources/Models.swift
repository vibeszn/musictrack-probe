import Foundation

// Plain data and logic with no Apple Music calls, so ci/test/main.swift can check it on the runner.

// MARK: - JSON

/// Any JSON value. Missing values are written as null, so "nil" and "0" can't be confused in an exported log.
enum JSONValue: Codable, Equatable {
    case null, bool(Bool), int(Int), double(Double), string(String), array([JSONValue]), object([String: JSONValue])

    static func of(_ v: String?) -> JSONValue { v.map { .string($0) } ?? .null }
    static func of(_ v: Int?) -> JSONValue { v.map { .int($0) } ?? .null }
    static func of(_ v: Double?) -> JSONValue { v.map { .double($0) } ?? .null }
    static func of(_ v: Bool?) -> JSONValue { v.map { .bool($0) } ?? .null }
    static func of(_ v: Date?) -> JSONValue { v.map { .string(timestamp($0)) } ?? .null }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    subscript(key: String) -> JSONValue {
        if case .object(let o) = self { return o[key] ?? .null }
        return .null
    }
    var items: [JSONValue] { if case .array(let a) = self { return a } else { return [] } }
    /// A string, or a whole number as text: Apple writes some IDs either way.
    var text: String? {
        switch self {
        case .string(let v): return v
        case .int(let v): return String(v)
        default: return nil
        }
    }
    var number: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .double(let v): return v
        default: return nil
        }
    }

    var pretty: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "could not show this value" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Local time with milliseconds and UTC offset.
func timestamp(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    f.timeZone = .current
    return f.string(from: date)
}

// MARK: - Readings

/// What MediaPlayer says about one track.
struct MPReading: Codable, Equatable {
    var persistentID: String
    var storeID: String          // playbackStoreID exactly as given; "0" or "" means no catalog ID
    var title: String
    var artist: String
    var disc: Int
    var track: Int
    var duration: Double
    var playCount: Int
    var skipCount: Int
    var lastPlayed: Date?
    var isCloudItem: Bool

    var catalogID: String? { storeID.isEmpty || storeID == "0" ? nil : storeID }

    var json: JSONValue {
        .object(["persistentID": .string(persistentID), "playbackStoreID": .string(storeID), "title": .string(title),
                 "artist": .string(artist), "disc": .int(disc), "track": .int(track), "duration": .double(duration),
                 "playCount": .int(playCount), "skipCount": .int(skipCount), "lastPlayedDate": .of(lastPlayed),
                 "isCloudItem": .bool(isCloudItem)])
    }
}

/// What MusicKit says about one track, read two ways because reports say play counts can be nil in one of them.
struct MKReading: Codable, Equatable {
    var id: String
    var kind: String             // "song" or "musicVideo"
    var catalogID: String?       // from playParameters
    var isrc: String?
    var title: String
    var disc: Int?
    var track: Int?
    var duration: Double?
    var playParameters: JSONValue
    /// From the album's tracks.
    var albumPlayCount: Int?
    var albumLastPlayed: Date?
    /// From a separate library request for the song. foundAsSong is false when that request didn't return it.
    var foundAsSong: Bool
    var songPlayCount: Int?
    var songLastPlayed: Date?

    var json: JSONValue {
        .object(["id": .string(id), "kind": .string(kind), "catalogID": .of(catalogID), "isrc": .of(isrc),
                 "title": .string(title), "disc": .of(disc), "track": .of(track), "duration": .of(duration),
                 "playParameters": playParameters,
                 "albumTracks": .object(["playCount": .of(albumPlayCount), "lastPlayedDate": .of(albumLastPlayed)]),
                 "songRequest": .object(["found": .bool(foundAsSong), "playCount": .of(songPlayCount),
                                         "lastPlayedDate": .of(songLastPlayed)])])
    }
}

/// What the Apple Music API says about one library track. These are the IDs MusicTrack stores.
struct APIReading: Equatable {
    var id: String               // i.…
    var playParamsCatalogID: String?
    var relationshipCatalogID: String?
    var isrc: String?
    var title: String
    var disc: Int?
    var track: Int?
    var duration: Double?
    var playParams: JSONValue

    var json: JSONValue {
        .object(["id": .string(id), "playParamsCatalogID": .of(playParamsCatalogID),
                 "relationshipCatalogID": .of(relationshipCatalogID), "isrc": .of(isrc), "title": .string(title),
                 "disc": .of(disc), "track": .of(track), "duration": .of(duration), "playParams": playParams])
    }
}

// MARK: - Matching

struct MatchKey {
    var ids: Set<String>
    var catalogIDs: Set<String>
    var isrc: String?
    var title: String
    var disc: Int?
    var track: Int?
    var duration: Double?
}

extension MPReading {
    var matchKey: MatchKey {
        // The same 64 bits can be written signed or unsigned, so try both.
        var ids: Set<String> = [persistentID]
        if let u = UInt64(persistentID) { ids.insert(String(Int64(bitPattern: u))) }
        return MatchKey(ids: ids, catalogIDs: Set([catalogID].compactMap { $0 }), isrc: nil, title: title,
                        disc: disc, track: track, duration: duration)
    }
}
extension MKReading {
    var matchKey: MatchKey {
        // musicKit_persistentID is undocumented but was MediaPlayer's persistentID in all 254 readings of build 5.2.
        MatchKey(ids: Set([id, playParameters["musicKit_persistentID"].text].compactMap { $0 }),
                 catalogIDs: Set([catalogID].compactMap { $0 }), isrc: isrc, title: title,
                 disc: disc, track: track, duration: duration)
    }
}
extension APIReading {
    var matchKey: MatchKey {
        MatchKey(ids: [id], catalogIDs: Set([playParamsCatalogID, relationshipCatalogID].compactMap { $0 }),
                 isrc: isrc, title: title, disc: disc, track: track, duration: duration)
    }
}

struct Match: Equatable {
    var index: Int
    var rule: String
}

func plain(_ s: String) -> String {
    s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
        .replacingOccurrences(of: "’", with: "'")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

/// For each left track, the right track it matches and the rule that matched it. Strongest rule first. A rule only
/// counts when it points to exactly one track in both directions; an ambiguous track stays unmatched.
func matchTracks(_ left: [MatchKey], _ right: [MatchKey]) -> [Match?] {
    func sameTitleAndLength(_ a: MatchKey, _ b: MatchKey) -> Bool {
        guard let x = a.duration, let y = b.duration else { return false }
        return plain(a.title) == plain(b.title) && abs(x - y) <= 3
    }
    let rules: [(String, (MatchKey, MatchKey) -> Bool)] = [
        ("ID", { !$0.ids.isDisjoint(with: $1.ids) }),
        ("catalog ID", { !$0.catalogIDs.isDisjoint(with: $1.catalogIDs) }),
        ("ISRC", { $0.isrc != nil && $0.isrc == $1.isrc }),
        ("title, length and position", {
            sameTitleAndLength($0, $1) && $0.track != nil && $0.track == $1.track && ($0.disc ?? 1) == ($1.disc ?? 1)
        }),
        ("title and length", sameTitleAndLength),
    ]
    var result = [Match?](repeating: nil, count: left.count)
    var free = Set(right.indices)
    for (name, fits) in rules {
        let open = left.indices.filter { result[$0] == nil }
        let options = open.map { l in free.filter { fits(left[l], right[$0]) } }
        for (l, found) in zip(open, options) {
            guard found.count == 1, let r = found.first,
                  options.filter({ $0.contains(r) }).count == 1 else { continue }
            result[l] = Match(index: r, rule: name)
            free.remove(r)
        }
    }
    return result
}

// MARK: - Snapshots

struct TrackRow: Codable, Equatable {
    var mp: MPReading
    var mk: MKReading?
    var rule: String?

    var json: JSONValue {
        .object(["mediaPlayer": mp.json, "musicKit": mk?.json ?? .null, "matchedBy": .of(rule)])
    }
}

struct Snapshot: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var label: String
    var autoMix: Bool
    var albumID: String
    var albumTitle: String
    var appBuild: String
    var systemBuild: String
    var libraryModified: Date?
    var rows: [TrackRow]
    var musicKitError: String?
    var unmatchedMusicKit: [MKReading]

    var json: JSONValue {
        .object(["id": .string(id.uuidString), "time": .of(date), "label": .string(label),
                 "autoMixSetByHand": .bool(autoMix), "albumPersistentID": .string(albumID),
                 "albumTitle": .string(albumTitle), "appBuild": .string(appBuild), "iosBuild": .string(systemBuild),
                 "libraryLastModified": .of(libraryModified), "tracks": .array(rows.map(\.json)),
                 "musicKitError": .of(musicKitError), "unmatchedMusicKit": .array(unmatchedMusicKit.map(\.json))])
    }
}

struct Change: Equatable, Identifiable {
    var track: String
    var field: String
    var before: String
    var after: String
    var id: String { track + field }
}

func show(_ v: Int?) -> String { v.map(String.init) ?? "nil" }
func show(_ v: Date?) -> String {
    v.map { $0.formatted(.dateTime.day().month(.abbreviated).hour().minute().second()) } ?? "nil"
}

/// Everything that differs between two snapshots of one album, oldest first.
func changes(from a: Snapshot, to b: Snapshot) -> [Change] {
    var result: [Change] = []
    let old = Dictionary(a.rows.map { ($0.mp.persistentID, $0) }, uniquingKeysWith: { first, _ in first })
    let newIDs = Set(b.rows.map(\.mp.persistentID))

    for new in b.rows {
        let name = "\(new.mp.disc)-\(new.mp.track) \(new.mp.title) [\(new.mp.persistentID)]"
        guard let was = old[new.mp.persistentID] else {
            result.append(Change(track: name, field: "track", before: "not there", after: "added")); continue
        }
        func count(_ field: String, _ x: Int?, _ y: Int?) {
            if x != y { result.append(Change(track: name, field: field, before: show(x), after: show(y))) }
        }
        func date(_ field: String, _ x: Date?, _ y: Date?) {
            let same = x == y || (x != nil && y != nil && abs(x!.timeIntervalSince(y!)) < 0.001)
            if !same {
                result.append(Change(track: name, field: field, before: x.map(timestamp) ?? "nil",
                                     after: y.map(timestamp) ?? "nil"))
            }
        }
        count("MediaPlayer playCount", was.mp.playCount, new.mp.playCount)
        count("MediaPlayer skipCount", was.mp.skipCount, new.mp.skipCount)
        date("MediaPlayer lastPlayedDate", was.mp.lastPlayed, new.mp.lastPlayed)
        switch (was.mk, new.mk) {
        case let (x?, y?):
            count("MusicKit playCount (album)", x.albumPlayCount, y.albumPlayCount)
            date("MusicKit lastPlayedDate (album)", x.albumLastPlayed, y.albumLastPlayed)
            if x.foundAsSong && y.foundAsSong {
                count("MusicKit playCount (song)", x.songPlayCount, y.songPlayCount)
                date("MusicKit lastPlayedDate (song)", x.songLastPlayed, y.songLastPlayed)
            } else if x.foundAsSong != y.foundAsSong {
                result.append(Change(track: name, field: "MusicKit song request",
                                     before: x.foundAsSong ? "found" : "not found",
                                     after: y.foundAsSong ? "found" : "not found"))
            }
        case (nil, nil): break
        case (let x, let y):
            // With an error on either side the readings are missing, not changed. The screen shows the error.
            if a.musicKitError == nil && b.musicKitError == nil {
                result.append(Change(track: name, field: "MusicKit match", before: x == nil ? "none" : "matched",
                                     after: y == nil ? "none" : "matched"))
            }
        }
    }
    for gone in a.rows where !newIDs.contains(gone.mp.persistentID) {
        result.append(Change(track: "\(gone.mp.disc)-\(gone.mp.track) \(gone.mp.title) [\(gone.mp.persistentID)]",
                             field: "track", before: "there", after: "gone"))
    }
    return result
}
