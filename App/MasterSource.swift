import Darwin
import Foundation

/// Keep the same take for the waveform, every render and synchronized dry playback.
final class MasterSource: Sendable {
    let url: URL
    let snapshot: URL
    let info: WavInfo
    let waveform: MasterWaveformData

    private init(url: URL, snapshot: URL, info: WavInfo, waveform: MasterWaveformData) {
        self.url = url
        self.snapshot = snapshot
        self.info = info
        self.waveform = waveform
    }

    deinit {
        try? FileManager.default.removeItem(at: snapshot.deletingLastPathComponent())
    }

    static func load(_ url: URL) async throws -> MasterSource {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            let files = FileManager.default
            let directory = files.temporaryDirectory.appendingPathComponent("MasterSource-" + UUID().uuidString)
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            do {
                let snapshot = directory.appendingPathComponent("Original.wav")
                try copy(url, to: snapshot)
                try Task.checkCancellation()
                let info = try validate(snapshot)
                let waveform = try await MasterWaveformData.load(url: snapshot)
                try Task.checkCancellation()
                guard abs(waveform.duration - info.duration) < 0.5 / info.sampleRate else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return MasterSource(url: url, snapshot: snapshot, info: info, waveform: waveform)
            } catch {
                try? files.removeItem(at: directory)
                throw error
            }
        }
        return try await withTaskCancellationHandler {
            let source = try await worker.value
            try Task.checkCancellation()
            return source
        } onCancel: {
            worker.cancel()
        }
    }

    private static func validate(_ url: URL) throws -> WavInfo {
        let info = try WavInfo(url: url)
        guard (1...2).contains(info.channelCount), (8_000...192_000).contains(info.sampleRate),
              info.duration >= 0.5, info.sampleCount <= 24_000_000 else { throw InvalidInput() }
        return info
    }

    private static func copy(_ url: URL, to snapshot: URL) throws {
        try Task.checkCancellation()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw InvalidInput()
        }
        _ = try validate(url)
        try Task.checkCancellation()

        // Reading through one descriptor also resolves symlinks instead of copying the link.
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var before = stat()
        guard fstat(input.fileDescriptor, &before) == 0 else { throw CocoaError(.fileReadUnknown) }
        try Data().write(to: snapshot, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: snapshot)
        defer { try? output.close() }
        var remaining = before.st_size
        while remaining > 0 {
            try Task.checkCancellation()
            let count = Int(min(remaining, 1_048_576))
            guard let block = try input.read(upToCount: count), !block.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try output.write(contentsOf: block)
            remaining -= Int64(block.count)
        }
        var after = stat()
        guard fstat(input.fileDescriptor, &after) == 0, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private struct InvalidInput: LocalizedError {
        var errorDescription: String? {
            "Choose a mono or stereo WAV at 8–192 kHz, at least half a second long and up to 24 million sample frames."
        }
    }
}
