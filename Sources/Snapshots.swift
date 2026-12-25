import SwiftUI

@MainActor
final class SnapshotStore: ObservableObject {
    static let shared = SnapshotStore()

    @Published private(set) var all: [Snapshot] = []
    @Published private(set) var problem: String?
    private var canSave = true

    private init() {
        do {
            let url = try appFile("snapshots.json")
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            all = try JSONDecoder().decode([Snapshot].self, from: Data(contentsOf: url))
        } catch {
            canSave = false      // never write over snapshots that couldn't be read
            problem = "Could not read saved snapshots, so new ones won't be saved: \(errorText(error))"
        }
    }

    func add(_ snapshot: Snapshot) {
        all.append(snapshot)
        guard canSave else { return }
        do {
            try JSONEncoder().encode(all).write(to: try appFile("snapshots.json"), options: .atomic)
            problem = nil
        } catch {
            problem = "Could not save the snapshot: \(errorText(error))"
        }
    }
}

/// Compares any two snapshots of one album.
struct CompareScreen: View {
    let albumID: String
    @ObservedObject private var store = SnapshotStore.shared
    @State private var first: UUID?
    @State private var second: UUID?
    @State private var result: [Change]?
    @State private var notes: [String] = []

    private var list: [Snapshot] { store.all.filter { $0.albumID == albumID } }

    var body: some View {
        List {
            Section {
                picker("From", $first)
                picker("To", $second)
                Button("Compare") { compare() }
                    .disabled(first == nil || second == nil || first == second)
            }
            if let result {
                Section(result.isEmpty ? "Nothing changed" : "\(result.count) changes") {
                    ForEach(notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(.red).textSelection(.enabled) }
                    ForEach(result) { change in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(change.track).font(.subheadline)
                            Text("\(change.field): \(change.before) → \(change.after)").font(.caption.monospaced())
                        }
                        .textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle("Compare")
        .onAppear {
            guard first == nil, list.count >= 2 else { return }
            first = list[list.count - 2].id
            second = list[list.count - 1].id
        }
        .onChange(of: first) { result = nil }
        .onChange(of: second) { result = nil }
    }

    private func picker(_ title: String, _ choice: Binding<UUID?>) -> some View {
        Picker(title, selection: choice) {
            Text("Choose").tag(UUID?.none)
            ForEach(list.reversed()) { Text("\(show($0.date)) \($0.label)").tag(UUID?.some($0.id)) }
        }
        .pickerStyle(.navigationLink)
    }

    private func compare() {
        guard var a = list.first(where: { $0.id == first }), var b = list.first(where: { $0.id == second }) else { return }
        if a.date > b.date { swap(&a, &b) }
        let found = changes(from: a, to: b)
        notes = [a, b].compactMap { s in s.musicKitError.map { "MusicKit failed in \"\(s.label)\": \($0)" } }
        result = found
        LogStore.shared.add("compare", "\(a.label) → \(b.label): \(found.count) changes", .object([
            "album": .string(a.albumTitle), "from": .string(a.id.uuidString), "to": .string(b.id.uuidString),
            "fromTime": .of(a.date), "toTime": .of(b.date), "notes": .array(notes.map { .string($0) }),
            "changes": .array(found.map {
                .object(["track": .string($0.track), "field": .string($0.field), "before": .string($0.before),
                         "after": .string($0.after)])
            }),
        ]))
    }
}
