// Checks the matching and comparing logic. Run by the check job: swiftc Sources/Models.swift Sources/PlaylistLogic.swift Sources/PlaybackLogic.swift ci/test/main.swift
import Foundation

var failures = 0
func expect(_ ok: Bool, _ what: String) {
    print(ok ? "ok    " : "FAIL  ", what)
    if !ok { failures += 1 }
}

func mp(_ id: String, _ title: String, track: Int = 1, disc: Int = 1, store: String = "0", length: Double = 200,
        plays: Int = 0, skips: Int = 0, last: Date? = nil) -> MPReading {
    MPReading(persistentID: id, storeID: store, title: title, artist: "A", disc: disc, track: track, duration: length,
              playCount: plays, skipCount: skips, lastPlayed: last, isCloudItem: false)
}
func mk(_ id: String, _ title: String, track: Int? = 1, disc: Int? = 1, catalog: String? = nil, length: Double? = 200,
        plays: Int? = nil) -> MKReading {
    MKReading(id: id, kind: "song", catalogID: catalog, isrc: nil, title: title, disc: disc, track: track,
              duration: length, playParameters: .null, albumPlayCount: plays, albumLastPlayed: nil,
              foundAsSong: true, songPlayCount: plays, songLastPlayed: nil)
}
func match(_ a: [MPReading], _ b: [MKReading]) -> [Match?] { matchTracks(a.map(\.matchKey), b.map(\.matchKey)) }

expect(match([mp("5", "x")], [mk("5", "y")]) == [Match(index: 0, rule: "ID")], "same ID")
expect(match([mp("18446744073709551615", "x")], [mk("-1", "y")]) == [Match(index: 0, rule: "ID")], "signed ID")
expect(match([mp("5", "x", store: "77")], [mk("i.a", "y", catalog: "77")]) == [Match(index: 0, rule: "catalog ID")],
       "same catalog ID")
expect(match([mp("5", "x"), mp("6", "y")], [mk("i.a", "q"), mk("i.b", "r")]) == [nil, nil],
       "store ID 0 never matches")
expect(match([mp("5", "Intro", track: 1), mp("6", "Intro", track: 9)], [mk("i.a", "Intro", track: 9), mk("i.b", "Intro", track: 1)])
       == [Match(index: 1, rule: "title, length and position"), Match(index: 0, rule: "title, length and position")],
       "repeated titles are told apart by position")
expect(match([mp("5", "Intro", track: 1), mp("6", "Intro", track: 2)], [mk("i.a", "Intro", track: nil), mk("i.b", "Intro", track: nil)])
       == [nil, nil], "ambiguous titles stay unmatched")
expect(match([mp("5", "Don’t")], [mk("i.a", "DON'T", track: 4, length: 202.9)]) == [Match(index: 0, rule: "title and length")],
       "title differences and 3 s of length are allowed")
expect(match([mp("5", "x")], [mk("i.a", "x", length: 204)]) == [nil], "4 s apart is not a match")

func snap(_ rows: [TrackRow], error: String? = nil) -> Snapshot {
    Snapshot(date: Date(), label: "t", autoMix: true, albumID: "1", albumTitle: "T", appBuild: "1", systemBuild: "1",
             libraryModified: nil, rows: rows, musicKitError: error, unmatchedMusicKit: [])
}
let played = Date(timeIntervalSinceReferenceDate: 800000000.123456)
let before = snap([TrackRow(mp: mp("5", "x"), mk: mk("i.a", "x"), rule: "r")])
let after = snap([TrackRow(mp: mp("5", "x", plays: 1, skips: 2, last: played), mk: mk("i.a", "x", plays: 0), rule: "r")])
expect(changes(from: before, to: before).isEmpty, "no changes against itself")
let found = changes(from: before, to: after)
expect(found.map(\.field) == ["MediaPlayer playCount", "MediaPlayer skipCount", "MediaPlayer lastPlayedDate",
                              "MusicKit playCount (album)", "MusicKit playCount (song)"], "each change is listed")
expect(found[3].before == "nil" && found[3].after == "0", "nil and 0 are different")
let failed = snap([TrackRow(mp: mp("5", "x"), mk: nil, rule: nil)], error: "offline")
expect(changes(from: before, to: failed).isEmpty, "a MusicKit error is not shown as a change")
expect(changes(from: before, to: snap([])).map(\.after) == ["gone"], "removed track")

let copy = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(after))
expect(changes(from: after, to: copy).isEmpty && copy.rows == after.rows, "a saved snapshot reads back the same")
expect(before.json.pretty.contains("\"playCount\" : null"), "nil is exported as null")
let raw = JSONValue.object(["a": .int(1), "b": .double(1.5), "c": .bool(true), "d": .null, "e": .array([.string("s")])])
expect(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(raw)) == raw, "JSON reads back the same")

// Playlist safety rules
func facts(_ ids: Set<String>, _ name: String = ProbePlaylist.name, marker: Bool = true) -> PlaylistFacts {
    PlaylistFacts(ids: ids, name: name, hasMarker: marker)
}
func refused(_ d: Decision) -> Bool { if case .refused = d { return true } else { return false } }
let other = facts(["p.9"], "MusicTrack Listening")
expect(mayEdit(savedIDs: ["p.1"], found: [other, facts(["p.1", "55"])]) == .allowed(1), "edits our playlist")
expect(refused(mayEdit(savedIDs: ["p.9"], found: [other])), "never edits another name, even with a saved ID")
expect(refused(mayEdit(savedIDs: ["p.1"], found: [facts(["p.2"])])), "never edits our name with another ID")
expect(refused(mayEdit(savedIDs: [], found: [facts(["p.1"])])), "never edits without a saved ID")
expect(refused(mayEdit(savedIDs: ["p.1"], found: [facts(["p.1"]), facts(["p.2"])])), "never edits when two match")
expect(refused(mayEdit(savedIDs: ["p.1"], found: [facts(["p.1"], "musictrack probe playlist")])), "the name must be exact")
expect(mayAdopt(found: [other, facts(["p.1"])]) == .allowed(1), "adopts one marked playlist")
expect(refused(mayAdopt(found: [facts(["p.1"], marker: false)])), "never adopts without the marker")
expect(refused(mayAdopt(found: [facts(["p.1"]), facts(["p.2"])])), "never adopts when two match")
expect(mayCreate(found: [other]) == .allowed(0) && refused(mayCreate(found: [facts(["p.1"])])), "creates only one")

// Playlist comparing
func pt(_ id: String, _ title: String = "t", catalog: String? = nil, length: Double = 100) -> PlaylistTrack {
    PlaylistTrack(ids: [id], catalogID: catalog, isrc: nil, title: title, artist: "A", duration: length, albumID: nil)
}
let list = [pt("1", "a"), pt("2", "b"), pt("3", "c")]
expect(comparePlaylist(expected: list, actual: list).exact, "same list is exact")
expect(comparePlaylist(expected: [], actual: []).exact, "two empty lists are exact")
let swapped = comparePlaylist(expected: list, actual: [list[0], list[2], list[1]])
expect(swapped.firstDifference == 2 && swapped.missing.isEmpty && swapped.extra.isEmpty, "wrong order is found")
let short = comparePlaylist(expected: list, actual: [list[0], list[2]])
expect(short.firstDifference == 2 && short.missing == [1] && short.extra.isEmpty, "missing track is found")
let long = comparePlaylist(expected: list, actual: list + [pt("4", "d")])
expect(long.firstDifference == 4 && long.extra == [3], "extra track is found")
expect(comparePlaylist(expected: [pt("1", "a", catalog: "7")], actual: [pt("x", "z", catalog: "7")]).rules == ["catalog ID": 1],
       "a changed library ID still matches by catalog ID")

// Expected queue
func q(_ ids: String...) -> [QueueTrack] { ids.map { QueueTrack(id: $0, title: "t" + $0) } }
var queue = ExpectedQueue()
queue.play(q("1", "2", "3"))
expect(queue.started("1") == "as expected, 1 of 3", "play starts at track 1")
queue.next(q("8", "9"), current: "1")
expect(queue.tracks.map(\.id) == ["1", "8", "9", "2", "3"], "next goes after the current song")
queue.end(q("5"), current: "8")
expect(queue.tracks.map(\.id) == ["1", "8", "9", "2", "3", "5"] && queue.at == 1, "end goes last, and the position follows")
expect(queue.started("8") == "still 2 of 6", "the same song isn't counted twice")
expect(queue.started("2").hasPrefix("JUMPED from 2 to 4"), "a jump is reported")
expect(queue.started("77").hasPrefix("NOT in"), "a foreign song is reported")
queue.next(q("8"), current: "77")
expect(queue.tracks.map(\.id) == ["8"] && queue.started("8") == "as expected, 1 of 1", "after a foreign song only our block is known")
queue.play(q("1"))
queue.next(q("1"), current: "1")
expect(queue.started("1") == "still 1 of 2", "a repeated album doesn't break the position")
queue.play([])
expect(queue.started(nil) == "nothing is playing" && queue.started("1") == "no expected queue", "an empty queue is safe")

if failures > 0 { print("\(failures) failed"); exit(1) }
print("all passed")
