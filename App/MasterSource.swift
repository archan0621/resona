import Darwin
import Foundation
import os

/// macOS can quit with SwiftUI state still alive. Only track directories created
/// by this process, so other windows or running copies never lose their files.
final class MasteringDirectory: Sendable {
    private static let active = OSAllocatedUnfairLock(initialState: Set<URL>())
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Resona-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        _ = Self.active.withLock { $0.insert(url) }
    }

    deinit { discard() }

    func discard() {
        guard Self.active.withLock({ $0.remove(url) }) != nil else { return }
        do { try FileManager.default.removeItem(at: url) }
        catch { _ = Self.active.withLock { $0.insert(url) } }
    }

    static func cleanUpOnTermination() {
        let urls = active.withLock { urls in
            defer { urls.removeAll() }
            return urls
        }
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }
}

/// Keep the same take for the waveform, every render and synchronized dry playback.
final class MasterSource: Sendable {
    let url: URL
    private let directory: MasteringDirectory
    var snapshot: URL { directory.url.appendingPathComponent("Original.wav") }
    let info: WavInfo
    let waveform: MasterWaveformData

    private init(url: URL, directory: MasteringDirectory, info: WavInfo, waveform: MasterWaveformData) {
        self.url = url
        self.directory = directory
        self.info = info
        self.waveform = waveform
    }

    func discardSnapshot() { directory.discard() }

    static func load(_ url: URL) async throws -> MasterSource {
        try await prepare { snapshot in
            try copy(url, to: snapshot)
            return url
        }
    }

    static func bounce(_ song: MIDIComposition, title: String, range: Range<Int>?, tail: Bool) async throws -> MasterSource {
        try Task.checkCancellation()
        let frames = try MIDITransport.bounceFrameCount(song, range: range, tail: tail)
        guard (22_050...24_000_000).contains(frames) else { throw BounceError.length }
        guard song.outputVolume > 0, song.hasAudibleContent else { throw BounceError.silent }
        return try await prepare(expectedFrames: frames) { snapshot in
            try MIDITransport.renderWAV(song, to: snapshot, range: range, tail: tail, floatingPoint: true)
            // The display name is also the suggested export stem. Never use it as a write path.
            return snapshot.deletingLastPathComponent().appendingPathComponent("Display", isDirectory: true)
                .appendingPathComponent(displayName(title)).appendingPathExtension("wav")
        }
    }

    private static func displayName(_ title: String) -> String {
        let separators = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.whitespacesAndNewlines)
        var name = title.components(separatedBy: separators).filter { !$0.isEmpty }.joined(separator: " ")
        if name.lowercased().hasSuffix(".wav") { name.removeLast(4) }
        let edges = CharacterSet(charactersIn: " .")
        var stem = ""
        for character in name.trimmingCharacters(in: edges) {
            guard stem.utf8.count + character.utf8.count <= 200 else { break }
            stem.append(character)
        }
        let result = stem.trimmingCharacters(in: edges)
        return result.isEmpty ? "Mix" : result
    }

    private static func prepare(expectedFrames: Int64? = nil,
                                write: @escaping @Sendable (URL) throws -> URL) async throws -> MasterSource {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let directory = try MasteringDirectory()
            let snapshot = directory.url.appendingPathComponent("Original.wav")
            let url = try write(snapshot)
            try Task.checkCancellation()
            let info = try validate(snapshot)
            if let expectedFrames {
                guard info.sampleRate == 44_100, info.sampleCount == expectedFrames, info.channelCount == 2,
                      info.bitsPerSample == 32 else { throw CocoaError(.fileReadCorruptFile) }
            }
            let waveform = try await MasterWaveformData.load(url: snapshot)
            try Task.checkCancellation()
            guard abs(waveform.duration - info.duration) < 0.5 / info.sampleRate else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if expectedFrames != nil, waveform.peak <= 0.00001 { throw BounceError.silent }
            return MasterSource(url: url, directory: directory, info: info, waveform: waveform)
        }
        return try await withTaskCancellationHandler {
            let source = try await worker.value
            try Task.checkCancellation()
            return source
        } onCancel: {
            worker.cancel()
        }
    }

    private enum BounceError: LocalizedError {
        case length, silent

        var errorDescription: String? {
            switch self {
            case .length: "Choose a mix or selection lasting at least half a second and up to 24 million frames at 44.1 kHz, including the tail."
            case .silent: "The mix has no audible signal. Check the selected range, mute and solo buttons, and output level."
            }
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
