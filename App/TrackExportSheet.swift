import AppKit
import SwiftUI

/// Track indices stay relative to the original arrangement, even for a subset.
struct TrackExport: Sendable {
    enum Format: String, Sendable, Identifiable {
        var id: Self { self }
        case wav = "WAV", midi = "MIDI"
    }

    struct Lane: Identifiable, Sendable {
        let format: Format
        let id: Int
        let audio: Bool
        let name: String
        let audible: Bool
        var filename: String {
            String(format: "%02d ", id + 1) + TrackExport.clean(name, fallback: "Track")
                + (format == .midi ? ".mid" : ".wav")
        }
    }

    let format: Format
    let song: MIDIComposition
    let folder: String
    let lanes: [Lane]

    init(song: MIDIComposition, title: String, format: Format = .wav) {
        self.format = format
        self.song = song
        folder = Self.clean(title, fallback: "Project") + (format == .midi ? " - MIDI Tracks" : " - Tracks")
        let soloing = song.soloing
        var lanes = [Lane]()
        for (index, track) in song.tracks.enumerated() where
            format == .midi ? track.hasExportableMIDI : track.hasPlayingNotes {
            lanes.append(Lane(format: format, id: index, audio: false, name: track.title,
                              audible: !track.muted && (!soloing || track.solo)))
        }
        for (index, stem) in song.stems.enumerated() where format == .wav && !stem.regions.isEmpty {
            let name = (stem.name as NSString).deletingPathExtension
            lanes.append(Lane(format: format, id: song.tracks.count + index, audio: true, name: name,
                              audible: !stem.muted && (!soloing || stem.solo)))
        }
        self.lanes = lanes
    }

    private static func clean(_ value: String, fallback: String) -> String {
        let separators = CharacterSet.controlCharacters.union(.whitespacesAndNewlines)
            .union(CharacterSet(charactersIn: "/:\\"))
        let name = value.components(separatedBy: separators).filter { !$0.isEmpty }.joined(separator: " ")
        var result = ""
        for character in name.trimmingCharacters(in: CharacterSet(charactersIn: " .")) {
            guard result.utf8.count + character.utf8.count <= 180 else { break }
            result.append(character)
        }
        return result.isEmpty ? fallback : result
    }

    func available(in range: Range<Int>?) -> [Lane] {
        guard format == .midi, let range else { return lanes }
        return lanes.filter { lane in
            let track = song.tracks[lane.id]
            return track.playbackNotes.contains {
                $0.startTick < range.upperBound && $0.startTick + $0.durationTicks > range.lowerBound
            } || track.playbackControls.contains { range.contains($0.tick) }
        }
    }

    func isolated(_ lane: Lane, includeOutput: Bool) -> MIDIComposition {
        var copy = song
        copy.active = 0
        if !includeOutput {
            copy.outputVolume = 1
            copy.outputEQ = nil
        }
        if lane.audio {
            var stem = song.stems[lane.id - song.tracks.count]
            stem.solo = false
            stem.muted = false
            copy.tracks = [MIDITrack()]
            copy.stems = [stem]
        } else {
            var track = song.tracks[lane.id]
            track.solo = false
            track.muted = false
            copy.tracks = [track]
            copy.stems = []
        }
        return copy
    }

    struct Options: Sendable {
        var selected: Set<Int>
        var range: Range<Int>? = nil
        var tail = true
        var includeOutput = false
    }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func write(to destination: URL, options: Options,
               progress: @MainActor @Sendable (Int, String) -> Void) async throws -> URL {
        try Task.checkCancellation()
        if let range = options.range {
            guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= song.endTick else {
                throw MIDIComposerError.invalidBounceRange
            }
        }
        let selected = available(in: options.range).filter { options.selected.contains($0.id) }
        guard !selected.isEmpty else { throw Failure(message: "Select one or more tracks.") }
        let tail = options.range == nil && options.tail
        let frames = format == .wav
            ? try MIDITransport.bounceFrameCount(song, range: options.range, tail: tail) : nil
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        if let frames {
            let space = try? destination.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            let required = (frames * 6 + 4096) * Int64(selected.count)
            if let available = space?.volumeAvailableCapacityForImportantUsage, available < required {
                throw Failure(message: "Free up space or choose another disk. This export needs about " +
                              ByteCountFormatter.string(fromByteCount: required, countStyle: .file) + ".")
            }
        }
        let files = FileManager.default
        // Stage beside the final directory so all tracks become visible together.
        let staging = destination.appendingPathComponent(".Resona-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        var committed = false
        defer { if !committed { try? files.removeItem(at: staging) } }
        for (index, lane) in selected.enumerated() {
            try Task.checkCancellation()
            await progress(index, lane.filename)
            try Task.checkCancellation()
            let url = staging.appendingPathComponent(lane.filename)
            do {
                let part = isolated(lane, includeOutput: options.includeOutput)
                if let frames {
                    try autoreleasepool {
                        try MIDITransport.renderWAV(part, to: url, range: options.range, tail: tail)
                    }
                    let info = try WavInfo(url: url)
                    guard info.sampleCount == frames, info.bitsPerSample == 24, info.channelCount == 2,
                          info.sampleRate == 44_100 else { throw MIDIComposerError.renderingFailed }
                } else {
                    let data: Data
                    if let range = options.range {
                        guard let excerpt = part.excerpt(in: range) else { throw MIDIComposerError.invalidBounceRange }
                        data = excerpt.midiData(endTick: range.count)
                    } else {
                        data = part.midiData()
                    }
                    try Task.checkCancellation()
                    try data.write(to: url, options: .withoutOverwriting)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw Failure(message: lane.filename + " — " + error.localizedDescription)
            }
        }
        var suffix = 1
        while true {
            try Task.checkCancellation()
            let name = suffix == 1 ? folder : folder + " \(suffix)"
            let final = destination.appendingPathComponent(name, isDirectory: true)
            do {
                try files.moveItem(at: staging, to: final)
                committed = true
                return final
            } catch CocoaError.fileWriteFileExists {
                suffix += 1
            }
        }
    }
}

struct TrackExportSheet: View {
    private let export: TrackExport
    private let selection: Range<Int>?
    private let selectionLanes: [TrackExport.Lane]
    private var lanes: [TrackExport.Lane] { options.range == nil ? export.lanes : selectionLanes }
    private var selectedCount: Int { lanes.filter { options.selected.contains($0.id) }.count }
    private var isMIDI: Bool { export.format == .midi }
    @Environment(\.dismiss) private var dismiss
    @State private var options: TrackExport.Options
    @State private var job: Task<Void, Never>?
    @State private var completed = 0
    @State private var filename = ""
    @State private var failure: String?
    @State private var result: URL?
    private let mint = Color(red: 0.35, green: 0.89, blue: 0.78)

    init(song: MIDIComposition, title: String, selection: Range<Int>?, format: TrackExport.Format = .wav) {
        let export = TrackExport(song: song, title: title, format: format)
        self.selectionLanes = export.available(in: selection)
        self.export = export
        self.selection = selection
        _options = State(initialValue: TrackExport.Options(selected: Set(export.lanes.filter { format == .midi || $0.audible }.map(\.id)),
                                                          range: selection))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Export Tracks as \(export.format.rawValue)", systemImage: isMIDI ? "pianokeys" : "waveform")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let result {
                Label("Saved \(selectedCount) aligned \(export.format.rawValue) files", systemImage: "checkmark.circle")
                    .foregroundStyle(mint)
                Text(result.path).textSelection(.enabled)
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result]) }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else if export.lanes.isEmpty {
                Text(isMIDI ? "Add MIDI notes or controller events before exporting."
                            : "Add audio regions or unmute MIDI notes before exporting tracks.")
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            } else {
                controls.disabled(job != nil)
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let job {
                    ProgressView(value: Double(completed), total: Double(selectedCount)) {
                        Text("\(completed + 1) / \(selectedCount)   \(filename)")
                            .lineLimit(1).truncationMode(.middle)
                    }
                    HStack {
                        Spacer()
                        Button(job.isCancelled ? "Stopping…" : "Stop Export") { job.cancel() }
                            .keyboardShortcut(.cancelAction).disabled(job.isCancelled)
                    }
                } else {
                    HStack {
                        Spacer()
                        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                        Button("Choose Folder…", action: chooseFolder)
                            .keyboardShortcut(.defaultAction).disabled(selectedCount == 0)
                    }
                }
            }
        }
        .padding(22).frame(width: 510, alignment: .leading)
        .background(Color(red: 0.085, green: 0.103, blue: 0.13))
        .environment(\.colorScheme, .dark).tint(mint)
        .interactiveDismissDisabled(job != nil)
        .onDisappear { job?.cancel() }
    }

    @ViewBuilder private var controls: some View {
        if let selection {
            let meter = export.song.meter
            Picker("Range", selection: $options.range) {
                Text("Entire project").tag(nil as Range<Int>?)
                Text("\(meter.position(selection.lowerBound)) – \(meter.position(selection.upperBound))")
                    .tag(Optional(selection))
            }
        }
        HStack {
            Text("\(selectedCount) of \(lanes.count) tracks").monospacedDigit()
            Spacer()
            Button("All") { options.selected = Set(export.lanes.map(\.id)) }
            Button("In Mix") { options.selected = Set(export.lanes.filter(\.audible).map(\.id)) }
            Button("None") { options.selected.removeAll() }
        }.controlSize(.small)
        if lanes.isEmpty {
            Text("No MIDI events in this range. Choose the entire project to see other tracks.")
                .font(.callout).foregroundStyle(.orange)
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(lanes) { lane in
                    Toggle(isOn: Binding(get: { options.selected.contains(lane.id) }, set: { selected in
                        if selected { options.selected.insert(lane.id) } else { options.selected.remove(lane.id) }
                    })) {
                        HStack {
                            Image(systemName: lane.audio ? "waveform" : "pianokeys").foregroundStyle(mint)
                            Text(lane.filename).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if !lane.audible { Text("Outside mix").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }.padding(10)
        }
        .frame(height: min(157, CGFloat(lanes.count) * 27 + 16))
        .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
        if isMIDI {
            Text("One .mid per track, with the same start and end, tempo, key, meter and markers. Tracks without events in the chosen range are omitted.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            wavOptions
        }
        Text("New folder   \(export.folder)").lineLimit(1).truncationMode(.middle)
    }

    @ViewBuilder private var wavOptions: some View {
        Toggle("Include output strip processing and volume", isOn: $options.includeOutput)
        if options.range == nil {
            Toggle("Include one second for release tails", isOn: $options.tail)
        }
        Text("Each checked track renders alone with its channel settings, ignoring track mute and solo. Stereo · 44.1 kHz · 24-bit")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !options.selected.isEmpty,
           let frames = try? MIDITransport.bounceFrameCount(export.song, range: options.range,
                                                            tail: options.tail && options.range == nil) {
            let bytes = (frames * 6 + 4096) * Int64(selectedCount)
            let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            Text(String(format: "%.3f s each  ·  About %@ total", Double(frames) / 44_100, size))
                .monospacedDigit().foregroundStyle(mint)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export Tracks"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        failure = nil
        completed = 0
        filename = ""
        let batch = export
        let settings = options
        job = Task {
            defer { job = nil }
            do {
                result = try await NativeAudioJobs.shared.run {
                    try await batch.write(to: destination, options: settings) { index, name in
                        completed = index
                        filename = name
                    }
                }
            } catch is CancellationError {
                failure = "Export stopped. No tracks were saved."
            } catch { failure = error.localizedDescription }
        }
    }
}
