import AppKit
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

struct MIDIProject: Codable, Equatable {
    private let version: Int
    let composition: MIDIComposition

    init(_ song: MIDIComposition) {
        if !song.sections.isEmpty { version = 19 }
        else if Self.hasSessions(song) { version = 18 }
        else if Self.hasNotes(song) { version = 17 }
        else if Self.hasColors(song) { version = 16 }
        else if Self.needsExtendedMix(song) { version = 15 }
        else if !song.markers.isEmpty { version = 14 }
        else if !song.meter.changes.isEmpty { version = 13 }
        else if let tempoVersion = Self.tempoVersion(song) { version = tempoVersion }
        else if song.meter != .common { version = 10 }
        else if Self.hasEventMutes(song) { version = 9 }
        else if song.tracks.contains(where: { !$0.controls.isEmpty }) { version = 8 }
        else if !song.keyChanges.isEmpty { version = 7 }
        else if song.tracks.contains(where: { $0.performance != nil }) { version = 6 }
        else if song.tracks.contains(where: { $0.accompaniment != nil }) { version = 5 }
        else { version = song.chords.isEmpty ? (song.stems.isEmpty ? 1 : 3) : 4 }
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

    private static func hasSessions(_ song: MIDIComposition) -> Bool {
        song.tracks.contains { $0.session != nil }
    }

    private static func hasNotes(_ song: MIDIComposition) -> Bool {
        song.projectNotes != nil || song.tracks.contains { $0.trackNotes != nil } ||
            song.stems.contains { $0.trackNotes != nil }
    }

    private static func hasColors(_ song: MIDIComposition) -> Bool {
        song.tracks.contains { $0.trackColor != nil } || song.stems.contains { $0.trackColor != nil }
    }

    private static func needsExtendedMix(_ song: MIDIComposition) -> Bool {
        song.hasChannelEffects || song.stems.contains { $0.regions.contains { $0.envelope != nil } } ||
        song.tracks.contains { track in
            track.customPatch != nil || track.controls.contains { $0.kind != .bend && $0.kind != .modulation }
        }
    }

    private static func hasEventMutes(_ song: MIDIComposition) -> Bool {
        song.tracks.contains { track in
            track.regionLayout?.contains(where: \.isMuted) == true || track.notes.contains(where: \.isMuted)
        }
    }

    // A step-only reader would silently discard the shape of a tempo transition.
    private static func tempoVersion(_ song: MIDIComposition) -> Int? {
        guard !song.tempoEvents.isEmpty else { return nil }
        return song.tempoEvents.contains { $0.curve != nil } ? 12 : 11
    }

    func validate() throws {
        let legacy = composition.stems.isEmpty ? version == 1 : (2...3).contains(version)
        let linked = composition.tracks.contains { $0.accompaniment != nil }
        let linkedVersion = composition.tracks.contains { $0.performance != nil } ? 6 : 5
        let compatible = linked ? version == linkedVersion : (composition.chords.isEmpty ? legacy : version == 4)
        let hasControls = composition.tracks.contains { !$0.controls.isEmpty }
        let earlier = composition.keyChanges.isEmpty ? compatible : version == 7
        let supported = hasControls ? version == 8 : earlier
        let compatibleMutes = Self.hasEventMutes(composition) ? version == 9 : supported
        let compatibleMeter = composition.meter == .common ? compatibleMutes : version == 10
        let compatibleTempo = Self.tempoVersion(composition).map { version == $0 } ?? compatibleMeter
        let compatibleChanges = composition.meter.changes.isEmpty ? compatibleTempo : version == 13
        let compatibleMarkers = composition.markers.isEmpty ? compatibleChanges : version == 14
        let compatibleMix = Self.needsExtendedMix(composition) ? version == 15 : compatibleMarkers
        let compatibleColors = Self.hasColors(composition) ? version == 16 : compatibleMix
        let compatibleNotes = Self.hasNotes(composition) ? version == 17 : compatibleColors
        let compatibleSessions = Self.hasSessions(composition) ? version == 18 : compatibleNotes
        guard composition.sections.isEmpty ? compatibleSessions : version == 19 else { throw Failure.unsupported }
        let song = composition
        guard song.outputEQ?.valid != false, (0...1).contains(song.outputVolume), (1...1024).contains(song.bars),
              (song.meter.changes.last?.tick ?? 0) < song.endTick,
              MIDITempoPoint.valid(song.tempoEvents, bpm: song.bpm, limit: song.endTick),
              Set(song.stems.map(\.id) + song.tracks.map(\.id)).count == song.stems.count + song.tracks.count,
              song.tracks.indices.contains(song.active), song.tracks.count < 65535,
              Set(song.tracks.map(\.id)).count == song.tracks.count else { throw Failure.invalid }
        let end = song.endTick
        let tempoMap = song.tempoMap
        guard song.stems.allSatisfy({ $0.isValid(tempoMap: tempoMap, bars: song.bars, meter: song.meter) }),
              SongSection.valid(song.sections, bars: song.bars),
              MIDIMarker.valid(song.markers, limit: end),
              KeyChange.valid(song.keyChanges, limit: end), ChordBlock.valid(song.chords, limit: end),
              song.hasSafeLoopExpansion else { throw Failure.invalid }
        let audioIDs = song.stems.flatMap { $0.regions.map(\.id) }
        guard Set(audioIDs).count == audioIDs.count else { throw Failure.invalid }
        for track in song.tracks {
            guard track.meter == song.meter, track.validControls(limit: end), track.performance?.valid(limit: end) != false,
                  track.session?.valid != false, track.matchesAccompaniment(song.chords), track.equalizer?.valid != false,
                  track.customPatch?.valid != false, track.program < 128, (track.variation ?? 0) < 128, (0...1).contains(track.volume), (-1...1).contains(track.pan),
                  Set(track.notes.map(\.id)).count == track.notes.count else { throw Failure.invalid }
            for note in track.notes {
                if let pitch = note.originalPitch, !(0...127).contains(pitch) { throw Failure.invalid }
                if let tick = note.originalTick, !(0..<1024 * MIDIMeter.maxBarTicks).contains(tick) { throw Failure.invalid }
                guard (0...127).contains(note.pitch), (1...127).contains(note.velocity),
                      (0..<end).contains(note.startTick), note.durationTicks > 0,
                      note.durationTicks <= end - note.startTick else { throw Failure.invalid }
            }
            if let layout = track.regionLayout {
                var previousEnd = 0
                var ids = Set<UUID>()
                for region in layout {
                    guard ids.insert(region.id).inserted, region.startTick >= previousEnd,
                          region.startTick < end, region.durationTicks > 0,
                          region.durationTicks <= end - region.startTick else { throw Failure.invalid }
                    if let period = region.loopPeriod, period <= 0 || period >= region.durationTicks {
                        throw Failure.invalid
                    }
                    previousEnd = region.endTick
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

    struct FileLink: Codable {
        let bookmark: Data
        let scoped: Bool
        let digest: Data

        init?(file: URL, bytes: Data) {
            if let data = try? file.bookmarkData(options: .withSecurityScope) {
                scoped = true
                bookmark = data
            } else if let data = try? file.bookmarkData(options: .minimalBookmark) {
                scoped = false
                bookmark = data
            } else {
                return nil
            }
            digest = Data(SHA256.hash(data: bytes))
        }

        func resolve() throws -> URL {
            var stale = false
            let options: URL.BookmarkResolutionOptions = scoped
                ? [.withSecurityScope, .withoutUI, .withoutMounting] : [.withoutUI, .withoutMounting]
            return try URL(resolvingBookmarkData: bookmark, options: options,
                           relativeTo: nil, bookmarkDataIsStale: &stale)
        }
    }

    private struct Recovery: Codable {
        let project: MIDIProject
        let link: FileLink?
    }

    private var link: FileLink?
    private(set) var recoveredWithoutFile = false

    static var recoveryFile: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.archan.resona", isDirectory: true)
            .appendingPathComponent("MIDI-Recovery.json")
    }

    func checkpoint(_ song: MIDIComposition, at file: URL = MIDIProjectSession.recoveryFile) throws {
        let bytes = try JSONEncoder().encode(Recovery(project: MIDIProject(song), link: link))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try bytes.write(to: file, options: .atomic)
    }

    func recover(from file: URL = MIDIProjectSession.recoveryFile) throws -> MIDIComposition {
        let recovery = try JSONDecoder().decode(Recovery.self, from: Data(contentsOf: file))
        try recovery.project.validate()
        reset()
        if let link = recovery.link {
            recoveredWithoutFile = true
            if let resolved = try? link.resolve(), resolved.isFileURL {
                let access = resolved.startAccessingSecurityScopedResource()
                defer { if access { resolved.stopAccessingSecurityScopedResource() } }
                if let bytes = try? Data(contentsOf: resolved),
                   Data(SHA256.hash(data: bytes)) == link.digest,
                   let disk = try? MIDIProject.read(bytes) {
                    url = resolved
                    saved = disk.composition
                    originalData = bytes
                    self.link = FileLink(file: resolved, bytes: bytes) ?? link
                    recoveredWithoutFile = false
                }
            }
        }
        return recovery.project.composition
    }

    var title: String { url?.deletingPathExtension().lastPathComponent ?? "Untitled" }

    func hasChanges(_ song: MIDIComposition) -> Bool {
        if let saved {
            return saved.projectNotes != song.projectNotes ||
                saved.sections != song.sections || saved.markers != song.markers || saved.keyChanges != song.keyChanges || saved.chords != song.chords ||
                saved.outputEQ != song.outputEQ || saved.outputVolume != song.outputVolume || saved.stems != song.stems ||
                saved.tracks != song.tracks || saved.bpm != song.bpm || saved.tempoEvents != song.tempoEvents ||
                saved.bars != song.bars || saved.meter != song.meter
        }
        guard song.sections.isEmpty, song.projectNotes == nil, song.markers.isEmpty, song.tempoEvents.isEmpty, song.meter == .common, song.keyChanges.isEmpty, song.chords.isEmpty,
              song.stems.isEmpty, song.tracks.count == 1 else { return true }
        return song.outputEQ != nil || song.outputVolume != 1 || song.bpm != 120 || song.bars != 16 || song.current != MIDITrack(id: song.current.id)
    }

    func reset() {
        link = nil
        recoveredWithoutFile = false
        url = nil
        originalData = nil
        saved = nil
    }

    func open(_ file: URL) throws -> MIDIComposition {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let bytes = try Data(contentsOf: file)
        let song = try MIDIProject.read(bytes).composition
        link = FileLink(file: file, bytes: bytes)
        recoveredWithoutFile = false
        url = file
        originalData = bytes
        saved = song
        return song
    }

    func write(_ song: MIDIComposition, to file: URL, replacing: Bool, history: ProjectHistory? = nil) throws {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        if !replacing {
            guard file == url, let originalData,
                  let current = try? Data(contentsOf: file), current == originalData else {
                throw MIDIProject.Failure.changed
            }
        }
        let bytes = try MIDIProject(song).data()
        if let history, let originalData, file == url, hasChanges(song),
           !replacing || (try? Data(contentsOf: file)) == originalData {
            try history.archive(originalData, for: file)
        }
        try bytes.write(to: file, options: .atomic)
        link = FileLink(file: file, bytes: bytes)
        recoveredWithoutFile = false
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
    let insertMIDI: () -> Void
    let importAudio: () -> Void
    let templates: () -> Void
    let openCollected: () -> Void
    let openRecent: (URL) -> Void
    let previous: (() -> Void)?
    let health: () -> Void
    let collect: () -> Void
    let controlBar: Binding<Bool>
    let customizeControlBar: () -> Void
    let largeBeats: Binding<Bool>
    let largeTime: Binding<Bool>
}

struct ProjectOpenMenu: View {
    let actions: ProjectActions?

    var body: some View {
        Button("Project Templates…") { actions?.templates() }
        let recent = NSDocumentController.shared.recentDocumentURLs.filter { $0.pathExtension.lowercased() == "resona" }
        Menu("Open Recent") {
            ForEach(recent, id: \.self) { url in
                Button(url.lastPathComponent + "  —  " + url.deletingLastPathComponent().lastPathComponent) {
                    actions?.openRecent(url)
                }
            }
        }.disabled(recent.isEmpty)
        Button("Open Collected Project…") { actions?.openCollected() }
        Button("Previous Saves…") { actions?.previous?() }.disabled(actions?.previous == nil)
    }
}

struct ProjectMediaMenu: View {
    let actions: ProjectActions?

    var body: some View {
        Button("Project Health…") { actions?.health() }
        Button("Collect Project and Media…") { actions?.collect() }
    }
}

extension FocusedValues {
    var projectActions: ProjectActions? {
        get { self[ProjectActions.self] }
        set { self[ProjectActions.self] = newValue }
    }
}

private struct ProjectVisibilityCommand: View {
    let name: String
    @Binding var visible: Bool

    var body: some View {
        Button(visible ? "Hide \(name)" : "Show \(name)") { visible.toggle() }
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
            ProjectOpenMenu(actions: actions).disabled(actions == nil)
            Divider()
            Button("Save Project") { actions?.save() }
                .keyboardShortcut("s").disabled(actions == nil)
            Button("Save Project As…") { actions?.saveAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(actions == nil)
            ProjectMediaMenu(actions: actions).disabled(actions == nil)
            Divider()
            Button("Import MIDI…") { actions?.importMIDI() }
                .keyboardShortcut("i").disabled(actions == nil)
            Button("Import MIDI at Playhead…") { actions?.insertMIDI() }
                .keyboardShortcut("i", modifiers: [.command, .option]).disabled(actions == nil)
            Button("Import Audio Files…") { actions?.importAudio() }
                .keyboardShortcut("i", modifiers: [.command, .shift]).disabled(actions == nil)
        }
        CommandGroup(after: .toolbar) {
            Group {
                ProjectVisibilityCommand(name: "Control Bar", visible: actions?.controlBar ?? .constant(false))
                Button("Customize Control Bar…") { actions?.customizeControlBar() }
                Divider()
                ProjectVisibilityCommand(name: "Large Beats Display", visible: actions?.largeBeats ?? .constant(false))
                ProjectVisibilityCommand(name: "Large Time Display", visible: actions?.largeTime ?? .constant(false))
            }
            .disabled(actions == nil)
        }
    }
}

extension UTType {
    static let resonaProject = UTType(filenameExtension: "resona", conformingTo: .data)!
}
