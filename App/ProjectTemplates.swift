import CryptoKit
import SwiftUI

struct ProjectTemplateStore: Sendable {
    struct Entry: Identifiable, Sendable {
        let name: String
        let details: String
        fileprivate let digest: Data
        var id: String { name }
    }

    struct Contents: Sendable {
        var templates: [Entry] = []
        var unreadable = 0
    }

    enum Failure: LocalizedError {
        case name, duplicate, invalid, changed

        var errorDescription: String? {
            switch self {
            case .name: "Enter a name of up to 64 characters without slashes, colons or a leading period."
            case .duplicate: "That template name is in use. Choose a different name."
            case .invalid: "This file is not a valid empty project template."
            case .changed: "The template changed on disk. Refresh the list and try again."
            }
        }
    }

    let directory: URL
    private let suffix = "resonatemplate"

    init(directory: URL = URL.applicationSupportDirectory
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.archan.resona", isDirectory: true)
        .appendingPathComponent("Templates", isDirectory: true)) {
        self.directory = directory
    }

    private func path(_ name: String) throws -> URL {
        guard !name.isEmpty, name.count <= 64, name.utf8.count <= 220, !name.hasPrefix("."),
              name.rangeOfCharacter(from: .controlCharacters.union(CharacterSet(charactersIn: "/:\\"))) == nil
        else { throw Failure.name }
        return directory.appendingPathComponent(name + "." + suffix, isDirectory: false)
    }

    private func files() throws -> [URL] {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        return try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            .filter { $0.pathExtension == suffix }
    }

    private func read(_ url: URL, matching entry: Entry? = nil) throws -> (MIDIComposition, Data) {
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw Failure.invalid }
        let bytes = try Data(contentsOf: url)
        let digest = Data(SHA256.hash(data: bytes))
        if let entry, entry.digest != digest { throw Failure.changed }
        let song = try MIDIProject.read(bytes).composition
        guard song.markers.isEmpty, song.chords.isEmpty, song.stems.isEmpty,
              song.tracks.allSatisfy({ track in
                  track.notes.isEmpty && track.controls.isEmpty && track.regionBars == nil &&
                  track.regionLayout == nil && track.accompaniment == nil && track.performance == nil
              }) else { throw Failure.invalid }
        return (song, digest)
    }

    func list() throws -> Contents {
        var result = Contents()
        for file in try files() {
            try Task.checkCancellation()
            do {
                let name = file.deletingPathExtension().lastPathComponent
                let (song, digest) = try read(path(name))
                let count = song.tracks.count
                let details = "\(count) \(count == 1 ? "instrument" : "instruments")  ·  \(song.bpm) BPM  ·  \(song.meter.title)  ·  \(song.bars) bars"
                result.templates.append(Entry(name: name, details: details, digest: digest))
            } catch {
                result.unreadable += 1
            }
        }
        result.templates.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return result
    }

    @discardableResult
    func save(_ source: MIDIComposition, as title: String) throws -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = try path(name)
        guard try !files().contains(where: { $0.lastPathComponent.caseInsensitiveCompare(url.lastPathComponent) == .orderedSame })
        else { throw Failure.duplicate }

        // Build an empty arrangement without invoking chord-following regeneration
        // or retaining links to any of the source project's audio recordings.
        var song = MIDIComposition(bpm: source.bpm, bars: source.bars, meter: source.meter)
        song.tempoEvents = source.tempoEvents
        song.keyChanges = source.keyChanges
        song.outputVolume = source.outputVolume
        song.outputEQ = source.outputEQ
        song.tracks = source.tracks.map { original in
            var part = original
            part.id = UUID()
            part.accompaniment = nil
            part.performance = nil
            part.regionLayout = nil
            part.regionBars = nil
            part.notes = []
            part.controls = []
            return part
        }
        song.active = source.active
        let bytes = try MIDIProject(song).data()
        // Publish a complete file in one move, with no overwrite on a competing save.
        let temporary = directory.appendingPathComponent("." + UUID().uuidString)
        try bytes.write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try FileManager.default.moveItem(at: temporary, to: url)
        return name
    }

    func instantiate(_ entry: Entry) throws -> MIDIComposition {
        var song = try read(path(entry.name), matching: entry).0
        song.tracks = song.tracks.map { original in
            var track = original
            track.id = UUID()
            return track
        }
        return song
    }

    func delete(_ entry: Entry) throws {
        let url = try path(entry.name)
        _ = try read(url, matching: entry)
        try FileManager.default.removeItem(at: url)
    }
}

struct ProjectTemplatesSheet: View {
    let song: MIDIComposition
    let apply: (MIDIComposition) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var contents = ProjectTemplateStore.Contents()
    @State private var name = ""
    @State private var selected: String?
    @State private var deletion: ProjectTemplateStore.Entry?
    @State private var busy = false
    @State private var message: String?
    private let store = ProjectTemplateStore()
    private var selection: ProjectTemplateStore.Entry? { contents.templates.first { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Project Templates", systemImage: "square.grid.2x2").font(.title2.bold())
                Spacer()
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh templates").accessibilityLabel("Refresh templates")
            }
            Text("Save the instrument tracks, mixer, project length, tempo, time signatures and keys. New projects start without recordings, notes, controllers, chords or markers.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Template name", text: $name).textFieldStyle(.roundedBorder)
                    .onSubmit { if canSave { save() } }
                Button("Save Current Setup", action: save).disabled(!canSave)
            }
            List(contents.templates, selection: $selected) { item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).fontWeight(.medium).lineLimit(1)
                    Text(item.details).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4).tag(item.id)
            }
            .frame(height: 220)
            .overlay {
                if busy { ProgressView().controlSize(.small) }
                else if contents.templates.isEmpty {
                    Text("No saved templates").foregroundStyle(.secondary)
                }
            }
            if let message { Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            else if contents.unreadable > 0 {
                Text("Skipped \(contents.unreadable) unreadable or incompatible template files.")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Delete…", role: .destructive) { deletion = selection }.disabled(selection == nil)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("New from Template") {
                    if let selection { create(selection) }
                }.buttonStyle(.borderedProminent).disabled(selection == nil)
            }
        }
        .padding(20).frame(width: 510)
        .disabled(busy)
        .onAppear { refresh() }
        .alert("Delete “\(deletion?.name ?? "")”?", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), presenting: deletion) { entry in
            Button("Delete", role: .destructive) {
                refresh { store in try store.delete(entry); return nil }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Projects created from this template will be kept.") }
    }

    private var canSave: Bool { !busy && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func save() {
        let song = song, name = name
        refresh { store in try store.save(song, as: name) }
    }

    private func refresh(_ edit: (@Sendable (ProjectTemplateStore) throws -> String?)? = nil) {
        guard !busy else { return }
        busy = true
        message = nil
        let store = store
        Task {
            defer { busy = false }
            do {
                let (updated, saved) = try await Task.detached(priority: .userInitiated) {
                    let saved = try edit?(store)
                    return (try store.list(), saved)
                }.value
                contents = updated
                if let saved {
                    selected = saved
                    name = ""
                } else if selection == nil { selected = nil }
            } catch { message = error.localizedDescription }
        }
    }

    private func create(_ entry: ProjectTemplateStore.Entry) {
        guard !busy else { return }
        busy = true
        let store = store
        Task {
            defer { busy = false }
            do {
                let output = try await Task.detached(priority: .userInitiated) { try store.instantiate(entry) }.value
                dismiss()
                apply(output)
            } catch { message = error.localizedDescription }
        }
    }
}
