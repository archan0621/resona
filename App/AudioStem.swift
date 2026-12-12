import AVFoundation
import Foundation

struct AudioStem: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    let name: String
    let bookmark: Data
    let scoped: Bool
    let rate: Double
    let frames: Int64
    let peaks: Data
    var startTick: Int
    var trimIn: Int64?
    var trimOut: Int64?
    var firstFrame: Int64 { trimIn ?? 0 }
    var endFrame: Int64 { trimOut ?? frames }
    var visibleFrames: Int64 { endFrame - firstFrame }
    var volume: Float = 1
    var pan: Float = 0
    var muted = false
    var solo = false

    enum Failure: LocalizedError {
        case unsupported(String), missing(String), tooLong
        var errorDescription: String? {
            switch self {
            case .unsupported(let name): "Could not read mono or stereo audio from “\(name)”."
            case .missing(let name): "“\(name)” is missing or changed. Relink it from the audio track menu."
            case .tooLong: "Audio would extend beyond the 1024-bar project limit."
            }
        }
    }

    static func read(_ url: URL, at tick: Int) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let length = file.length
        guard (1...2).contains(format.channelCount), length > 0, length <= Int64(UInt32.max),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16384),
              let channels = buffer.floatChannelData else { throw Failure.unsupported(url.lastPathComponent) }
        let bucket = max(1, (length + 4095) / 4096)
        var peaks = [UInt8](repeating: 0, count: Int((length + bucket - 1) / bucket))
        var offset: Int64 = 0
        while offset < length {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: UInt32(min(length - offset, 16384)))
            guard buffer.frameLength > 0 else { break }
            var index = 0
            while index < Int(buffer.frameLength) {
                let bin = (offset + Int64(index)) / bucket
                let end = min(Int(buffer.frameLength), Int((bin + 1) * bucket - offset))
                var peak: Float = 0
                for channel in 0..<Int(format.channelCount) {
                    let samples = channels[channel]
                    for i in index..<end { peak = max(peak, abs(samples[i])) }
                }
                if peak.isFinite { peaks[Int(bin)] = max(peaks[Int(bin)], UInt8(min(1, peak) * 255)) }
                index = end
            }
            offset += Int64(buffer.frameLength)
        }
        guard offset > 0 else { throw Failure.unsupported(url.lastPathComponent) }
        let scoped = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
        let link = try scoped ?? url.bookmarkData(options: .minimalBookmark)
        return Self(name: url.lastPathComponent, bookmark: link, scoped: scoped != nil,
                    rate: format.sampleRate, frames: offset, peaks: Data(peaks), startTick: tick)
    }

    func open() throws -> AVAudioFile {
        var stale = false
        var options: URL.BookmarkResolutionOptions = [.withoutMounting, .withoutUI]
        if scoped { options.insert(.withSecurityScope) }
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: options, relativeTo: nil,
                                 bookmarkDataIsStale: &stale), url.isFileURL else { throw Failure.missing(name) }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate == rate,
              file.length >= frames, (1...2).contains(file.processingFormat.channelCount) else {
            throw Failure.missing(name)
        }
        return file
    }

    func durationTicks(bpm: Int) -> Int {
        max(1, Int(ceil((Double(visibleFrames) - 0.5) / framesPerTick(bpm))))
    }

    private func framesPerTick(_ bpm: Int) -> Double {
        rate * 60 / Double(bpm * MIDIComposition.ticksPerBeat)
    }

    enum Edit { case move, left, right }

    func edited(_ edit: Edit, by delta: Int, bpm: Int, bars: Int, minimum: Int) -> Self {
        var result = self
        let limit = bars * MIDIComposition.ticksPerBar
        let duration = durationTicks(bpm: bpm)
        let keep = min(duration, max(1, minimum))
        let scale = framesPerTick(bpm)
        switch edit {
        case .move:
            result.startTick = min(limit - duration, max(0, startTick + delta))
        case .left:
            let available = Int((Double(firstFrame) / scale).rounded())
            let shift = min(duration - keep, max(-min(startTick, available), delta))
            let frame = max(0, firstFrame + Int64((Double(shift) * scale).rounded()))
            guard frame < endFrame else { return self }
            result.startTick += shift
            result.trimIn = frame == 0 ? nil : frame
        case .right:
            let length = min(limit - startTick, max(keep, duration + delta))
            guard length != duration else { return self }
            let frame = min(frames, firstFrame + Int64((Double(length) * scale).rounded()))
            guard frame > firstFrame else { return self }
            result.trimOut = frame == frames ? nil : frame
        }
        return result.isValid(bpm: bpm, bars: bars) ? result : self
    }

    func isValid(bpm: Int, bars: Int) -> Bool {
        (1...Int64(UInt32.max)).contains(frames) && (1...768000).contains(rate) &&
        firstFrame >= 0 && endFrame <= frames && firstFrame < endFrame &&
        !bookmark.isEmpty && (1...4096).contains(peaks.count) &&
        (0...1).contains(volume) && (-1...1).contains(pan) &&
        startTick >= 0 && startTick <= bars * MIDIComposition.ticksPerBar - durationTicks(bpm: bpm)
    }

    func matchesTimeline(_ other: Self) -> Bool {
        id == other.id && startTick == other.startTick && bookmark == other.bookmark &&
            firstFrame == other.firstFrame && endFrame == other.endFrame
    }
}

extension MIDIComposition {
    var soloing: Bool { tracks.contains(where: \.solo) || stems.contains(where: \.solo) }
    var hasAudibleContent: Bool {
        !audibleTracks.isEmpty || stems.contains { !$0.muted && (!soloing || $0.solo) }
    }

    func requiredBars(at tempo: Int) -> Int {
        let unit = Self.ticksPerBar
        let audioEnd = stems.map { $0.startTick + $0.durationTicks(bpm: tempo) }.max() ?? 0
        return max(tracks.map(\.length).max() ?? 1, (audioEnd + unit - 1) / unit)
    }

    mutating func restoreStem(_ id: UUID) throws {
        guard let index = stems.firstIndex(where: { $0.id == id }) else { return }
        var full = stems[index].edited(.left, by: -stems[index].startTick, bpm: bpm, bars: bars, minimum: 1)
        full.trimIn = nil
        full.trimOut = nil
        guard full.isValid(bpm: bpm, bars: 1024) else { throw AudioStem.Failure.tooLong }
        stems[index] = full
        bars = max(bars, requiredBars(at: bpm))
    }

    mutating func addStems(_ incoming: [AudioStem], replacing id: UUID? = nil) throws {
        var song = self
        if let id {
            guard let index = stems.firstIndex(where: { $0.id == id }), var replacement = incoming.first else {
                throw MIDIProject.Failure.invalid
            }
            let old = stems[index]
            replacement.id = old.id
            replacement.startTick = old.startTick
            let ratio = replacement.rate / old.rate
            if let start = old.trimIn { replacement.trimIn = Int64((Double(start) * ratio).rounded()) }
            if let end = old.trimOut {
                replacement.trimOut = min(replacement.frames, Int64((Double(end) * ratio).rounded()))
            }
            guard replacement.firstFrame < replacement.endFrame else { throw AudioStem.Failure.unsupported(replacement.name) }
            replacement.volume = old.volume
            replacement.pan = old.pan
            replacement.muted = old.muted
            replacement.solo = old.solo
            song.stems[index] = replacement
        } else {
            song.stems += incoming
        }
        guard song.stems.allSatisfy({ $0.isValid(bpm: bpm, bars: 1024) }) else { throw AudioStem.Failure.tooLong }
        song.bars = max(bars, song.requiredBars(at: bpm))
        self = song
    }
}

/// Schedule source frames on the same engine as the instrument sequencer.
/// Short cycles loop in memory. Longer cycles stream from disk two passes ahead.
final class StemPlayer {
    let id: UUID
    let node = AVAudioPlayerNode()
    let file: AVAudioFile
    let rate: Double
    let delay: Int64
    let offset: Int64
    let count: UInt32
    let cycleFrames: Double?
    private var scheduled = 0

    init?(_ stem: AudioStem, in engine: AVAudioEngine, bpm: Int, origin: Int, end: Int, loop: Bool) throws {
        let framesPerTick = stem.rate * 60 / Double(bpm * MIDIComposition.ticksPerBeat)
        let start = Int64((Double(stem.startTick - origin) * framesPerTick).rounded())
        let length = Double(end - origin) * framesPerTick
        let limit = Int64(length.rounded())
        let delay = max(0, start)
        let offset = stem.firstFrame + max(0, -start)
        let count = min(stem.endFrame - offset, limit - delay)
        guard count > 0 else { return nil }
        self.id = stem.id
        self.rate = stem.rate
        self.delay = delay
        self.offset = offset
        self.count = UInt32(count)
        self.file = try stem.open()
        self.cycleFrames = loop && length > stem.rate * 2 ? length : nil
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
        if loop && cycleFrames == nil {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(limit)),
                  let segment = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: self.count),
                  let channels = buffer.floatChannelData, let input = segment.floatChannelData else {
                throw MIDIComposerError.renderingFailed
            }
            file.framePosition = offset
            try file.read(into: segment, frameCount: self.count)
            buffer.frameLength = buffer.frameCapacity
            for channel in 0..<Int(file.processingFormat.channelCount) {
                channels[channel].update(repeating: 0, count: Int(limit))
                channels[channel].advanced(by: Int(delay)).update(from: input[channel], count: Int(segment.frameLength))
            }
            node.scheduleBuffer(buffer, at: nil, options: .loops)
        } else {
            enqueue()
            if loop { enqueue() }
        }
        node.prepare(withFrameCount: 4096)
    }

    private func enqueue() {
        let frame = delay + Int64((Double(scheduled) * (cycleFrames ?? 0)).rounded())
        node.scheduleSegment(file, startingFrame: offset, frameCount: count,
                             at: AVAudioTime(sampleTime: frame, atRate: rate))
        scheduled += 1
    }

    func refill() {
        guard let cycleFrames, let render = node.lastRenderTime,
              let time = node.playerTime(forNodeTime: render) else { return }
        while Double(scheduled - 1) * cycleFrames <= Double(time.sampleTime) { enqueue() }
    }

    static func attach(to engine: AVAudioEngine, song: MIDIComposition, origin: Int = 0,
                       cycle: Range<Int>? = nil) throws -> [StemPlayer] {
        let players = try song.stems.compactMap {
            try StemPlayer($0, in: engine, bpm: song.bpm, origin: cycle?.lowerBound ?? origin,
                           end: cycle?.upperBound ?? song.bars * MIDIComposition.ticksPerBar, loop: cycle != nil)
        }
        mix(players, song: song)
        return players
    }

    static func mix(_ players: [StemPlayer], song: MIDIComposition) {
        let soloing = song.soloing
        for player in players {
            guard let stem = song.stems.first(where: { $0.id == player.id }) else { continue }
            player.node.volume = stem.muted || (soloing && !stem.solo) ? 0 : stem.volume
            player.node.pan = stem.pan
        }
    }
}
