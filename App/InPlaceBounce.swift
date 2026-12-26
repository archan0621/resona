import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct InPlaceBounce: Sendable {
    let song: MIDIComposition
    let index: Int
    let range: Range<Int>?
    let muteSource: Bool

    enum Failure: LocalizedError {
        case empty, exists, unlinked(String)
        var errorDescription: String? {
            switch self {
            case .empty: "Choose a range containing notes on this track and check the channel volume."
            case .exists: "A file already exists here. Choose a new name for the bounced audio."
            case .unlinked(let name): "Saved “\(name)” but could not link the file. Use Import Audio Files to add it."
            }
        }
    }

    var span: Range<Int> { range ?? 0..<song.endTick }

    func source() throws -> MIDIComposition {
        guard song.tracks.indices.contains(index), !span.isEmpty, span.lowerBound >= 0,
              span.upperBound <= song.endTick else { throw MIDIComposerError.invalidBounceRange }
        var source = song.tracks[index]
        guard source.volume > 0, source.playbackNotes.contains(where: {
            $0.startTick < span.upperBound && $0.startTick + $0.durationTicks > span.lowerBound
        }) else { throw Failure.empty }
        source.muted = false
        source.solo = false
        var isolated = song
        isolated.active = 0
        isolated.tracks = [source]
        isolated.stems = []
        isolated.outputVolume = 1
        isolated.outputEQ = nil
        return isolated
    }

    func write(to destination: URL) async throws -> MIDIComposition {
        try Task.checkCancellation()
        let isolated = try source()
        let frames = try MIDITransport.bounceFrameCount(isolated, range: range, tail: false)
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        let files = FileManager.default
        guard !files.fileExists(atPath: destination.path) else { throw Failure.exists }
        // Render and analyze on the destination volume. Only publish the complete file.
        let scratch = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: scratch) }
        let staged = scratch.appendingPathComponent("Track.wav")
        try MIDITransport.renderWAV(isolated, to: staged, range: range, tail: false, floatingPoint: true)
        let audio = try AudioStem.read(staged, at: span.lowerBound)
        guard audio.frames == frames, audio.rate == 44_100,
              audio.isValid(tempoMap: song.tempoMap, bars: song.bars, meter: song.meter)
        else { throw MIDIComposerError.renderingFailed }
        try Task.checkCancellation()
        do {
            try files.moveItem(at: staged, to: destination)
        } catch CocoaError.fileWriteFileExists {
            throw Failure.exists
        }

        // The original bookmark points at the temporary path. Rebind it after publication.
        let scoped = try? destination.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
        guard let link = scoped ?? (try? destination.bookmarkData(options: .minimalBookmark)) else {
            throw Failure.unlinked(destination.lastPathComponent)
        }
        var bounce = AudioStem(name: destination.lastPathComponent, bookmark: link, scoped: scoped != nil,
                               rate: audio.rate, frames: audio.frames, peaks: audio.peaks, regions: audio.regions)
        var result = song
        bounce.trackColor = song.tracks[index].trackColor
        bounce.solo = song.tracks[index].solo
        if range == nil && muteSource {
            result.tracks[index].muted = true
            result.tracks[index].solo = false
        }
        result.stems.append(bounce)
        return result
    }
}

struct InPlaceBounceSheet: View {
    let song: MIDIComposition
    let index: Int
    let selection: Range<Int>?
    let apply: (MIDIComposition) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var range: Range<Int>?
    @State private var muteSource = true
    @State private var failure: String?
    @State private var job: Task<Void, Never>?
    @State private var stopping = false
    private let mint = Color(red: 0.35, green: 0.89, blue: 0.78)

    init(song: MIDIComposition, index: Int, selection: Range<Int>?, apply: @escaping (MIDIComposition) -> Void) {
        self.song = song
        self.index = index
        self.selection = selection
        self.apply = apply
        _range = State(initialValue: selection)
    }

    private var request: InPlaceBounce {
        InPlaceBounce(song: song, index: index, range: range, muteSource: muteSource)
    }

    private var title: String {
        song.tracks.indices.contains(index) ? song.tracks[index].title : "Instrument"
    }

    var body: some View {
        let check = Result {
            try MIDITransport.bounceFrameCount(request.source(), range: range, tail: false)
        }
        VStack(alignment: .leading, spacing: 14) {
            Label("Bounce in Place", systemImage: "waveform")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(title).lineLimit(1).truncationMode(.middle)
            VStack(alignment: .leading, spacing: 10) {
                if let selection {
                    Picker("Range", selection: $range) {
                        Text("Entire track").tag(nil as Range<Int>?)
                        Text("Selected range").tag(Optional(selection))
                    }.onChange(of: range) { failure = nil }
                }
                switch check {
                case .success(let frames):
                    HStack {
                        Text(song.meter.position(request.span.lowerBound))
                        Image(systemName: "arrow.right")
                        Text(song.meter.position(request.span.upperBound))
                        Spacer()
                        Text(String(format: "%.3f s", Double(frames) / 44_100)).foregroundStyle(mint)
                    }.font(.headline.monospacedDigit())
                case .failure(let error):
                    warning(error.localizedDescription)
                }
                if range == nil {
                    Toggle("Mute original MIDI track", isOn: $muteSource)
                } else {
                    Text("The MIDI stays active. Mute the original notes to avoid doubling.")
                        .foregroundStyle(.orange)
                }
            }.disabled(job != nil)
            Text("Creates a linked stereo WAV at the original position with the track’s volume, pan and effects. Output processing is excluded. Keep the file with your project.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("44.1 kHz  ·  32-bit float  ·  Exact range").font(.caption).foregroundStyle(.secondary)
            if let failure { warning(failure) }
            Divider()
            HStack {
                if let job {
                    ProgressView().controlSize(.small)
                    Text(stopping ? "Stopping…" : "Rendering audio…")
                    Spacer()
                    Button("Stop") { stopping = true; job.cancel() }
                        .disabled(stopping).keyboardShortcut(.cancelAction)
                } else {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Save WAV…", action: chooseOutput)
                        .keyboardShortcut(.defaultAction).disabled((try? check.get()) == nil)
                }
            }
        }
        .padding(22).frame(width: 470, alignment: .leading)
        .background(Color(red: 0.085, green: 0.103, blue: 0.13))
        .environment(\.colorScheme, .dark).tint(mint)
        .interactiveDismissDisabled(job != nil)
        .onDisappear { job?.cancel() }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func chooseOutput() {
        let panel = NSSavePanel()
        panel.title = "Bounce in Place"
        panel.prompt = "Bounce"
        panel.allowedContentTypes = [.wav]
        panel.canCreateDirectories = true
        let lane = TrackExport.Lane(format: .wav, id: index, audio: false, name: title, audible: true)
        panel.nameFieldStringValue = lane.filename
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let bounce = request
        failure = nil
        stopping = false
        job = Task {
            defer { job = nil }
            do {
                let result = try await NativeAudioJobs.shared.run {
                    try await bounce.write(to: destination)
                }
                apply(result)
                dismiss()
            } catch is CancellationError {
                failure = nil
            } catch { failure = error.localizedDescription }
        }
    }
}
