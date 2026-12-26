import AppKit
import AVFoundation
import SwiftUI

struct MarkerBounce: Sendable {
    struct Section: Identifiable, Sendable {
        var id: Int { ticks.lowerBound }
        let ticks: Range<Int>
        let frames: Range<Int64>
        let filename: String
    }

    let song: MIDIComposition
    let folder: String
    let sections: [Section]
    var marked: Set<Int> { Set(song.markers.map(\.tick)) }

    init(song: MIDIComposition, title: String) {
        self.song = song
        folder = Self.safeName(title, fallback: "Project") + " - Sections"
        let grid = AudioFrameGrid(rate: 44_100, tempoMap: song.tempoMap)
        var parts: [Section] = []
        func append(_ range: Range<Int>, _ filename: String) {
            let frames = grid.frame(at: range.lowerBound)..<grid.frame(at: range.upperBound)
            parts.append(Section(ticks: range, frames: frames, filename: filename + ".wav"))
        }
        if let first = song.markers.first, first.tick > 0 {
            append(0..<first.tick, "00 Before First Marker")
        }
        let width = max(2, String(song.markers.count).count)
        for (index, marker) in song.markers.enumerated() {
            guard let range = song.markerRange(at: marker.tick) else { continue }
            let name = Self.safeName(marker.name, fallback: "Marker \(index + 1)")
            append(range, String(format: "%0*d ", Int32(width), Int32(index + 1)) + name)
        }
        sections = parts
    }

    private static func safeName(_ raw: String, fallback: String) -> String {
        let invalid = CharacterSet.controlCharacters.union(.whitespacesAndNewlines)
            .union(CharacterSet(charactersIn: "/:\\"))
        let clean = raw.components(separatedBy: invalid).filter { !$0.isEmpty }
            .joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        var name = ""
        for character in clean {
            guard name.utf8.count + character.utf8.count <= 180 else { break }
            name.append(character)
        }
        return name.isEmpty ? fallback : name
    }

    func write(to destination: URL, selected: Set<Int>,
               progress: @MainActor @Sendable (Int, String) -> Void) async throws -> URL {
        try Task.checkCancellation()
        let parts = sections.filter { selected.contains($0.id) }
        guard let first = parts.first, let last = parts.last else { throw MIDIComposerError.invalidBounceRange }
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        let files = FileManager.default
        let staging = destination.appendingPathComponent(".Resona-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        var published = false
        defer { if !published { try? files.removeItem(at: staging) } }

        // One continuous pass keeps held notes, instrument variation and effects
        // coherent at cuts. Fall back to independent passes for oversized mixes.
        let span = first.ticks.lowerBound..<last.ticks.upperBound
        let scratch = staging.appendingPathComponent(".mix.wav")
        let shared = parts.count > 1 && (try? MIDITransport.bounceFrameCount(
            song, range: span, tail: false, floatingPoint: true)) != nil
        if shared {
            await progress(0, "Rendering mix…")
            try MIDITransport.renderWAV(song, to: scratch, range: span, tail: false, floatingPoint: true)
        }
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            await progress(index, part.filename)
            try Task.checkCancellation()
            let url = staging.appendingPathComponent(part.filename)
            try autoreleasepool {
                if shared {
                    try Self.copyFrames(from: scratch, offset: part.frames.lowerBound - first.frames.lowerBound,
                                        count: Int64(part.frames.count), to: url)
                } else {
                    try MIDITransport.renderWAV(song, to: url, range: part.ticks, tail: false)
                }
            }
            let info = try WavInfo(url: url)
            guard info.sampleCount == Int64(part.frames.count), info.bitsPerSample == 24,
                  info.channelCount == 2, info.sampleRate == 44_100 else { throw MIDIComposerError.renderingFailed }
        }
        if shared { try files.removeItem(at: scratch) }
        var suffix = 1
        while true {
            try Task.checkCancellation()
            let name = suffix == 1 ? folder : folder + " \(suffix)"
            let result = destination.appendingPathComponent(name, isDirectory: true)
            do {
                try files.moveItem(at: staging, to: result)
                published = true
                return result
            } catch CocoaError.fileWriteFileExists {
                suffix += 1
            }
        }
    }

    private static func copyFrames(from source: URL, offset: Int64, count: Int64, to url: URL) throws {
        let input = try AVAudioFile(forReading: source)
        input.framePosition = offset
        let output = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false
        ])
        defer { if #available(macOS 15.0, *) { output.close() } }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 16384)
        else { throw MIDIComposerError.renderingFailed }
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            let frames = AVAudioFrameCount(min(remaining, Int64(buffer.frameCapacity)))
            try input.read(into: buffer, frameCount: frames)
            guard buffer.frameLength == frames else { throw MIDIComposerError.renderingFailed }
            try output.write(from: buffer)
            remaining -= Int64(frames)
        }
    }
}

struct MarkerBounceSheet: View {
    private let batch: MarkerBounce
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<Int>
    @State private var job: Task<Void, Never>?
    @State private var completed = 0
    @State private var status = ""
    @State private var failure: String?
    @State private var result: URL?
    private let mint = Color(red: 0.35, green: 0.89, blue: 0.78)

    init(song: MIDIComposition, title: String) {
        let batch = MarkerBounce(song: song, title: title)
        self.batch = batch
        _selected = State(initialValue: batch.marked)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Export Marker Sections as WAV", systemImage: "flag")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let result {
                Label("Saved \(selected.count) sections", systemImage: "checkmark.circle").foregroundStyle(mint)
                Text(result.path).textSelection(.enabled)
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result]) }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else if batch.sections.isEmpty {
                Text("Add a marker to the arrangement to define the first section.")
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            } else {
                controls.disabled(job != nil)
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if let job {
                    ProgressView(value: Double(completed), total: Double(selected.count)) {
                        Text("\(completed + 1) / \(selected.count)   \(status)").lineLimit(1).truncationMode(.middle)
                    }
                    HStack {
                        Spacer()
                        Button("Stop Export") { job.cancel() }.keyboardShortcut(.cancelAction)
                    }
                } else {
                    HStack {
                        Spacer()
                        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                        Button("Choose Folder…", action: chooseFolder)
                            .keyboardShortcut(.defaultAction).disabled(selected.isEmpty)
                    }
                }
            }
        }
        .padding(22).frame(width: 535, alignment: .leading)
        .background(Color(red: 0.085, green: 0.103, blue: 0.13))
        .environment(\.colorScheme, .dark).tint(mint)
        .interactiveDismissDisabled(job != nil)
        .onDisappear { job?.cancel() }
    }

    @ViewBuilder private var controls: some View {
        HStack {
            Text("\(selected.count) of \(batch.sections.count) selected").monospacedDigit()
            Spacer()
            Button("All") { selected = Set(batch.sections.map(\.id)) }
            Button("None") { selected.removeAll() }
        }.controlSize(.small)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                ForEach(batch.sections) { part in
                    Toggle(isOn: Binding(get: { selected.contains(part.id) }, set: { enabled in
                        if enabled { selected.insert(part.id) } else { selected.remove(part.id) }
                    })) {
                        HStack {
                            Text(part.filename).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(batch.song.meter.position(part.id)).monospacedDigit().foregroundStyle(.secondary)
                            Text(String(format: "%.3f s", Double(part.frames.count) / 44100)).monospacedDigit()
                        }
                    }
                }
            }.padding(10)
        }
        .frame(height: min(215, CGFloat(batch.sections.count) * 30 + 16))
        .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
        Text("The full mix is cut at each marker and the project end, with no added tails. Stereo · 44.1 kHz · 24-bit")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Text("New folder   \(batch.folder)").lineLimit(1).truncationMode(.middle)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Sections"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        failure = nil
        completed = 0
        status = ""
        let export = batch
        let ids = selected
        job = Task {
            defer { job = nil }
            do {
                result = try await NativeAudioJobs.shared.run {
                    try await export.write(to: destination, selected: ids) { index, name in
                        completed = index
                        status = name
                    }
                }
            } catch is CancellationError {
                failure = "Export stopped. No sections were saved."
            } catch { failure = error.localizedDescription }
        }
    }
}
