import Foundation

// The rules that decide whether the app may write, and how a playlist is compared. No Apple Music calls, so
// ci/test/main.swift can check them on the runner.

enum ProbePlaylist {
    static let name = "MusicTrack Probe Playlist"
    static let marker = "mtprobe-4e1c9a"
    static let description = "Test playlist made by MusicTrack Probe. Safe to delete. \(marker)"
}

/// What the rules need to know about a playlist in the library.
struct PlaylistFacts: Equatable {
    /// MusicKit ID, library ID and persistent ID: Apple may change which one it reports after a sync.
    var ids: Set<String>
    var name: String
    var hasMarker: Bool
}

enum Decision: Equatable {
    case allowed(Int)            // index of the playlist
    case refused(String)
}

/// The rule for every edit: exactly one playlist has our exact name, and its ID is one we saved.
func mayEdit(savedIDs: Set<String>, found: [PlaylistFacts]) -> Decision {
    let named = found.indices.filter { found[$0].name == ProbePlaylist.name }
    guard !savedIDs.isEmpty else { return .refused("No saved playlist ID. Create the playlist, or use Find.") }
    guard let only = named.first else { return .refused("No playlist is called \"\(ProbePlaylist.name)\".") }
    guard named.count == 1 else { return .refused("\(named.count) playlists have that name, so none will be edited.") }
    guard !found[only].ids.isDisjoint(with: savedIDs) else {
        return .refused("The playlist's ID \(found[only].ids.sorted()) isn't one we saved \(savedIDs.sorted()).")
    }
    return .allowed(only)
}

/// The rule for taking over a playlist after a reinstall. The user must also confirm it on screen.
func mayAdopt(found: [PlaylistFacts]) -> Decision {
    let named = found.indices.filter { found[$0].name == ProbePlaylist.name }
    guard let only = named.first else { return .refused("No playlist is called \"\(ProbePlaylist.name)\".") }
    guard named.count == 1 else { return .refused("\(named.count) playlists have that name, so none will be used.") }
    guard found[only].hasMarker else { return .refused("Its description doesn't contain the marker \(ProbePlaylist.marker).") }
    return .allowed(only)
}

/// The rule for creating: only when nothing has that name yet.
func mayCreate(found: [PlaylistFacts]) -> Decision {
    let named = found.filter { $0.name == ProbePlaylist.name }.count
    return named == 0 ? .allowed(0) : .refused("\(named) playlist(s) already have that name. Use Find instead.")
}

struct PlaylistTrack: Codable, Equatable {
    var ids: [String]            // every library ID known for the track
    var catalogID: String?
    var isrc: String?
    var title: String
    var artist: String
    var duration: Double?
    var albumID: String?         // MediaPlayer album ID, only for expected tracks

    var matchKey: MatchKey {
        MatchKey(ids: Set(ids), catalogIDs: Set([catalogID].compactMap { $0 }), isrc: isrc, title: title,
                 disc: nil, track: nil, duration: duration)
    }
    var json: JSONValue {
        .object(["ids": .array(ids.map { .string($0) }), "catalogID": .of(catalogID), "isrc": .of(isrc),
                 "title": .string(title), "artist": .string(artist), "duration": .of(duration)])
    }
}

private let sameTrackRules: [(String, (MatchKey, MatchKey) -> Bool)] = [
    ("ID", { !$0.ids.isDisjoint(with: $1.ids) }),
    ("catalog ID", { !$0.catalogIDs.isDisjoint(with: $1.catalogIDs) }),
    ("ISRC", { $0.isrc != nil && $0.isrc == $1.isrc }),
    ("title and length", {
        guard let x = $0.duration, let y = $1.duration else { return false }
        return plain($0.title) == plain($1.title) && abs(x - y) <= 3
    }),
]

struct PlaylistVerdict: Equatable {
    var expected: Int
    var actual: Int
    var firstDifference: Int?    // position counted from 1
    var rules: [String: Int]     // how the tracks in the right position were matched
    var missing: [Int]           // indexes into expected
    var extra: [Int]             // indexes into actual

    var exact: Bool { firstDifference == nil }
    var text: String {
        if exact {
            let how = rules.sorted { $0.key < $1.key }.map { "\($0.value) by \($0.key)" }.joined(separator: ", ")
            return "Exact match, \(actual) tracks" + (how.isEmpty ? "" : " (\(how))")
        }
        let content = missing.isEmpty && extra.isEmpty ? "same tracks, wrong order"
            : "\(missing.count) missing, \(extra.count) extra"
        return "Different: expected \(expected), found \(actual), first difference at \(firstDifference ?? 0), \(content)"
    }
}

func comparePlaylist(expected: [PlaylistTrack], actual: [PlaylistTrack]) -> PlaylistVerdict {
    let a = expected.map(\.matchKey), b = actual.map(\.matchKey)
    var rules: [String: Int] = [:]
    var first: Int?
    var openA = Set(a.indices), openB = Set(b.indices)
    for i in 0..<max(a.count, b.count) {
        if i < a.count, i < b.count, let rule = sameTrackRules.first(where: { $0.1(a[i], b[i]) }) {
            rules[rule.0, default: 0] += 1
            openA.remove(i)
            openB.remove(i)
        } else if first == nil {
            first = i + 1
        }
    }
    for (_, same) in sameTrackRules {
        for i in openA.sorted() {
            if let j = openB.sorted().first(where: { same(a[i], b[$0]) }) {
                openA.remove(i)
                openB.remove(j)
            }
        }
    }
    return PlaylistVerdict(expected: a.count, actual: b.count, firstDifference: first, rules: rules,
                           missing: openA.sorted(), extra: openB.sorted())
}
