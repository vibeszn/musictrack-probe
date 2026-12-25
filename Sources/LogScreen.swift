import SwiftUI
import UIKit

struct LogScreen: View {
    @ObservedObject private var log = LogStore.shared
    @State private var note = ""
    @State private var askClear = false
    @State private var exported: ExportedFile?
    @State private var exportProblem: String?

    var body: some View {
        NavigationStack {
            List {
                if let problem = log.problem { ErrorText(problem) }
                if let exportProblem { ErrorText(exportProblem) }
                Section {
                    TextField("Note, e.g. \"played track 3 on the iPad\"", text: $note, axis: .vertical)
                    Button("Add note") {
                        log.add("note", note)
                        note = ""
                    }
                    .disabled(note.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Section("\(log.entries.count) entries, newest first") {
                    ForEach(log.entries.reversed()) { entry in
                        NavigationLink {
                            ScrollView {
                                Text("\(entry.time)\nbuild \(entry.appBuild), iOS \(entry.iosVersion) (\(entry.iosBuild))\n\(entry.message)\n\n\(entry.values.pretty)")
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding()
                            }
                            .navigationTitle(entry.kind)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.message).font(.subheadline).lineLimit(4)
                                    .foregroundStyle(entry.kind == "error" ? .red : .primary)
                                Text("\(entry.time) · \(entry.kind)").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("This build") {
                    LabeledContent("Version", value: "\(DeviceInfo.appVersion) (\(DeviceInfo.appBuild))")
                    LabeledContent("iOS", value: "\(DeviceInfo.systemVersion) (\(DeviceInfo.systemBuild))")
                    LabeledContent("Model", value: DeviceInfo.model)
                }
            }
            .navigationTitle("Log")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Clear", role: .destructive) { askClear = true } }
                ToolbarItem(placement: .topBarTrailing) { Button("Export") { export() } }
            }
            .confirmationDialog("Clear the log? Export it first if you need it. Snapshots are kept.",
                                isPresented: $askClear, titleVisibility: .visible) {
                Button("Clear log", role: .destructive) { log.clear() }
            }
            .sheet(item: $exported) { ShareSheet(url: $0.url) }
        }
    }

    private func export() {
        do {
            exported = ExportedFile(url: try log.export())
            exportProblem = nil
        } catch {
            exportProblem = errorText(error)
        }
    }
}

struct ExportedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct ErrorText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.footnote).foregroundStyle(.red).textSelection(.enabled) }
}
