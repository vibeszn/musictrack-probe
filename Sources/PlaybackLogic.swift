import Foundation

// What the Music app's queue should hold after each action. Apps can't read that queue, so the app predicts it and
// checks each song that starts. No Apple Music calls, so ci/test/main.swift can check it on the runner.

struct QueueTrack: Codable, Equatable {
    var id: String               // MediaPlayer persistentID
    var title: String
}

struct ExpectedQueue: Codable, Equatable {
    private(set) var tracks: [QueueTrack] = []
    /// The song playing now, or -1 when it isn't one of ours.
    private(set) var at = -1

    mutating func play(_ block: [QueueTrack]) {
        tracks = block
        at = -1
    }

    /// Straight after the current song. If that song isn't ours, the rest of the queue is unknown and is dropped.
    mutating func next(_ block: [QueueTrack], current: String?) {
        sync(current)
        if at < 0 { tracks = [] }
        tracks.insert(contentsOf: block, at: at + 1)
    }

    mutating func end(_ block: [QueueTrack], current: String?) {
        sync(current)
        if at < 0 { tracks = [] }
        tracks += block
    }

    /// Call when a song starts. Says whether it is the one that should have come next.
    mutating func started(_ id: String?) -> String {
        guard let id else { return "nothing is playing" }
        guard !tracks.isEmpty else { return "no expected queue" }
        let wanted = at + 1 < tracks.count ? tracks[at + 1].title : "the end of the queue"
        if at >= 0, tracks[at].id == id { return "still \(at + 1) of \(tracks.count)" }
        guard let found = position(of: id) else {
            at = -1
            return "NOT in the expected queue, expected \(wanted)"
        }
        let before = at
        at = found
        if found == before + 1 { return "as expected, \(found + 1) of \(tracks.count)" }
        return "JUMPED from \(before + 1) to \(found + 1) of \(tracks.count), expected \(wanted)"
    }

    private mutating func sync(_ current: String?) {
        guard let current else { at = -1; return }
        if at >= 0, tracks[at].id == current { return }
        at = position(of: current) ?? -1
    }

    /// Looks ahead first, because the same album can be queued twice.
    private func position(of id: String) -> Int? {
        tracks.indices.first { $0 > at && tracks[$0].id == id } ?? tracks.firstIndex { $0.id == id }
    }

    /// The next few titles, for comparing with the Music app by eye.
    func upcoming(_ count: Int) -> [String] { tracks.dropFirst(at + 1).prefix(count).map(\.title) }
}
