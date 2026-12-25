import Foundation

struct LogEntry: Codable, Identifiable {
    var id = UUID()
    var time: String
    var appVersion: String
    var appBuild: String
    var iosVersion: String
    var iosBuild: String
    var kind: String             // "app", "access", "album", "snapshot", "compare", "ids", "note" or "error"
    var message: String
    var values: JSONValue
}

/// Full error text: type, domain, code, description and raw value.
func describe(_ error: Error) -> JSONValue {
    let e = error as NSError
    var out: [String: JSONValue] = [
        "type": .string(String(reflecting: type(of: error))), "domain": .string(e.domain), "code": .int(e.code),
        "description": .string(error.localizedDescription), "raw": .string(String(reflecting: error)),
    ]
    if let under = e.userInfo[NSUnderlyingErrorKey] as? Error { out["underlying"] = describe(under) }
    return .object(out)
}

func errorText(_ error: Error) -> String {
    let e = error as NSError
    return "\(String(reflecting: type(of: error))) · \(e.domain) \(e.code)\n\(error.localizedDescription)\n\(String(reflecting: error))"
}

func appFile(_ name: String) throws -> URL {
    try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        .appendingPathComponent(name)
}

/// The test log: one JSON object per line, written as it happens so a crash loses nothing.
@MainActor
final class LogStore: ObservableObject {
    static let shared = LogStore()

    @Published private(set) var entries: [LogEntry] = []
    /// Set when the log can't be read or saved. Shown on every screen that matters.
    @Published private(set) var problem: String?

    private init() {
        do {
            let url = try appFile("log.jsonl")
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            let lines = try Data(contentsOf: url).split(separator: UInt8(ascii: "\n"))
            entries = lines.compactMap { try? JSONDecoder().decode(LogEntry.self, from: Data($0)) }
            if entries.count != lines.count { problem = "\(lines.count - entries.count) log lines could not be read." }
        } catch {
            problem = "Could not read the log: \(errorText(error))"
        }
    }

    func add(_ kind: String, _ message: String, _ values: JSONValue = .null) {
        let entry = LogEntry(time: timestamp(Date()), appVersion: DeviceInfo.appVersion, appBuild: DeviceInfo.appBuild,
                             iosVersion: DeviceInfo.systemVersion, iosBuild: DeviceInfo.systemBuild,
                             kind: kind, message: message, values: values)
        entries.append(entry)
        do {
            let url = try appFile("log.jsonl")
            var line = try JSONEncoder().encode(entry)
            line.append(UInt8(ascii: "\n"))
            if FileManager.default.fileExists(atPath: url.path) {
                let file = try FileHandle(forWritingTo: url)
                defer { try? file.close() }
                try file.seekToEnd()
                try file.write(contentsOf: line)
            } else {
                try line.write(to: url)
            }
        } catch {
            problem = "Could not save the log: \(errorText(error))"
        }
    }

    func add(_ doing: String, error: Error) { add("error", "\(doing) failed: \(error.localizedDescription)", describe(error)) }

    func clear() {
        do {
            let url = try appFile("log.jsonl")
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            entries = []
            problem = nil
        } catch {
            problem = "Could not clear the log: \(errorText(error))"
        }
    }

    /// One JSON file with the log and every snapshot.
    func export() throws -> URL {
        let log = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(entries))
        let all: JSONValue = .object([
            "app": .string("MusicTrack Probe"), "exported": .string(timestamp(Date())),
            "version": .string(DeviceInfo.appVersion), "build": .string(DeviceInfo.appBuild),
            "ios": .string(DeviceInfo.systemVersion), "iosBuild": .string(DeviceInfo.systemBuild),
            "model": .string(DeviceInfo.model), "log": log, "logProblem": .of(problem),
            "snapshots": .array(SnapshotStore.shared.all.map(\.json)),
            "snapshotProblem": .of(SnapshotStore.shared.problem),
        ])
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("musictrack-probe-\(stamp.string(from: Date())).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(all).write(to: url, options: .atomic)
        return url
    }
}
