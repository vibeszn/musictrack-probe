// Checks the matching and comparing logic. Run by the check job: swiftc Sources/Models.swift ci/test/main.swift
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

if failures > 0 { print("\(failures) failed"); exit(1) }
print("all passed")
