import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MIDIProject: Codable, Equatable {
    private let version: Int
    let composition: MIDIComposition

    init(_ song: MIDIComposition) {
        version = 1
        composition = song
    }

    enum Failure: LocalizedError {
        case unsupported, invalid, changed

        var errorDescription: String? {
            switch self {
            case .unsupported: "This project requires a different version of Resona."
            case .invalid: "This project contains invalid tracks, notes, or regions."
            case .changed: "The project on disk changed or moved. Use Save As to keep your edits separately."
            }
        }
    }

    func data() throws -> Data {
        try validate()
        return try JSONEncoder().encode(self)
    }

    static func read(_ data: Data) throws -> MIDIProject {
        let project = try JSONDecoder().decode(Self.self, from: data)
        try project.validate()
        return project
    }

    private func validate() throws {
        guard version == 1 else { throw Failure.unsupported }
        let song = composition
        guard (4...999).contains(song.bpm), (1...1024).contains(song.bars),
              song.tracks.indices.contains(song.active), song.tracks.count < 65535,
              Set(song.tracks.map(\.id)).count == song.tracks.count else { throw Failure.invalid }
        let end = song.bars * MIDIComposition.ticksPerBar
        for track in song.tracks {
            guard track.program < 128, (0...1).contains(track.volume), (-1...1).contains(track.pan),
                  Set(track.notes.map(\.id)).count == track.notes.count else { throw Failure.invalid }
            for note in track.notes {
                guard (0...127).contains(note.pitch), (1...127).contains(note.velocity),
                      (0..<end).contains(note.startTick), note.durationTicks > 0,
                      note.durationTicks <= end - note.startTick else { throw Failure.invalid }
            }
            if let layout = track.regionLayout {
                var previousEnd = 0
                var ids = Set<UUID>()
                for region in layout {
                    guard ids.insert(region.id).inserted, region.start >= previousEnd,
                          region.start < song.bars, region.bars > 0,
                          region.bars <= song.bars - region.start else { throw Failure.invalid }
                    previousEnd = region.end
                }
                var reconciled = track
                reconciled.reconcileRegions()
                guard reconciled.regionLayout == layout else { throw Failure.invalid }
            } else if let bars = track.regionBars, !(1...song.bars).contains(bars) {
                throw Failure.invalid
            }
        }
    }
}

@MainActor
final class MIDIProjectSession: ObservableObject {
    @Published private(set) var url: URL?
    @Published private(set) var saved: MIDIComposition?
    private var originalData: Data?

    var title: String { url?.deletingPathExtension().lastPathComponent ?? "Untitled" }

    func hasChanges(_ song: MIDIComposition) -> Bool {
        if let saved {
            return saved.tracks != song.tracks || saved.bpm != song.bpm || saved.bars != song.bars
        }
        guard song.tracks.count == 1 else { return true }
        return song.bpm != 120 || song.bars != 16 || song.current != MIDITrack(id: song.current.id)
    }

    func reset() {
        url = nil
        originalData = nil
        saved = nil
    }

    func open(_ file: URL) throws -> MIDIComposition {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let bytes = try Data(contentsOf: file)
        let song = try MIDIProject.read(bytes).composition
        url = file
        originalData = bytes
        saved = song
        return song
    }

    func write(_ song: MIDIComposition, to file: URL, replacing: Bool) throws {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        if !replacing {
            guard file == url, let originalData,
                  let current = try? Data(contentsOf: file), current == originalData else {
                throw MIDIProject.Failure.changed
            }
        }
        let bytes = try MIDIProject(song).data()
        try bytes.write(to: file, options: .atomic)
        url = file
        originalData = bytes
        saved = song
    }
}

struct ProjectActions: FocusedValueKey {
    typealias Value = ProjectActions
    let new: () -> Void
    let open: () -> Void
    let save: () -> Void
    let saveAs: () -> Void
    let importMIDI: () -> Void
}

extension FocusedValues {
    var projectActions: ProjectActions? {
        get { self[ProjectActions.self] }
        set { self[ProjectActions.self] = newValue }
    }
}

struct ProjectCommands: Commands {
    @FocusedValue(\.projectActions) private var actions

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New MIDI Project…") { actions?.new() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(actions == nil)
            Button("Open Project…") { actions?.open() }
                .keyboardShortcut("o").disabled(actions == nil)
            Divider()
            Button("Save Project") { actions?.save() }
                .keyboardShortcut("s").disabled(actions == nil)
            Button("Save Project As…") { actions?.saveAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(actions == nil)
            Divider()
            Button("Import MIDI…") { actions?.importMIDI() }
                .keyboardShortcut("i").disabled(actions == nil)
        }
    }
}

extension UTType {
    static let resonaProject = UTType(filenameExtension: "resona", conformingTo: .data)!
}
