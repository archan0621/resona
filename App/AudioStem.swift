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
    var regions: [AudioRegion]
    var volume: Float = 1
    var pan: Float = 0
    var equalizer: ChannelEQ?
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
                    rate: format.sampleRate, frames: offset, peaks: Data(peaks),
                    regions: [AudioRegion(startTick: tick, firstFrame: 0, endFrame: offset)])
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

    func framesPerTick(_ bpm: Int) -> Double {
        rate * 60 / Double(bpm * MIDIComposition.ticksPerBeat)
    }

    func isValid(bpm: Int, bars: Int, meter: MIDIMeter = .common) -> Bool {
        guard (1...Int64(UInt32.max)).contains(frames), (1...768000).contains(rate),
              !bookmark.isEmpty, (1...4096).contains(peaks.count),
              equalizer?.valid != false, (0...1).contains(volume), (-1...1).contains(pan),
              Set(regions.map(\.id)).count == regions.count else { return false }
        return regions.allSatisfy {
            $0.firstFrame >= 0 && $0.endFrame <= frames && $0.firstFrame < $0.endFrame &&
            $0.startTick >= 0 && $0.startTick <= bars * meter.barTicks - $0.duration(framesPerTick(bpm))
        }
    }

    func matchesTimeline(_ other: Self) -> Bool {
        id == other.id && bookmark == other.bookmark && regions == other.regions
    }

    // Keep one decoder and sample-rate converter across an unedited cut.
    func playbackRegions(bpm: Int) -> [AudioRegion] {
        let scale = framesPerTick(bpm)
        var result = [AudioRegion]()
        for region in regions.sorted(by: { $0.startTick < $1.startTick }) {
            if let last = result.last, last.endFrame == region.firstFrame,
               last.frame(at: region.startTick, scale: scale) == region.firstFrame {
                result[result.count - 1].endFrame = region.endFrame
            } else {
                result.append(region)
            }
        }
        return result
    }
}

extension AudioStem {
    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = try data.decode(UUID.self, forKey: .id)
        name = try data.decode(String.self, forKey: .name)
        bookmark = try data.decode(Data.self, forKey: .bookmark)
        scoped = try data.decode(Bool.self, forKey: .scoped)
        rate = try data.decode(Double.self, forKey: .rate)
        frames = try data.decode(Int64.self, forKey: .frames)
        peaks = try data.decode(Data.self, forKey: .peaks)
        volume = try data.decode(Float.self, forKey: .volume)
        equalizer = try data.decodeIfPresent(ChannelEQ.self, forKey: .equalizer)
        pan = try data.decode(Float.self, forKey: .pan)
        muted = try data.decode(Bool.self, forKey: .muted)
        solo = try data.decode(Bool.self, forKey: .solo)
        if data.contains(.regions) {
            regions = try data.decode([AudioRegion].self, forKey: .regions)
        } else {
            enum Legacy: CodingKey { case startTick, trimIn, trimOut }
            let old = try decoder.container(keyedBy: Legacy.self)
            regions = [try AudioRegion(id: id, startTick: old.decode(Int.self, forKey: .startTick),
                                       firstFrame: old.decodeIfPresent(Int64.self, forKey: .trimIn) ?? 0,
                                       endFrame: old.decodeIfPresent(Int64.self, forKey: .trimOut) ?? frames)]
        }
    }
}

struct AudioRegion: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var startTick: Int
    var firstFrame: Int64
    var endFrame: Int64
    var visibleFrames: Int64 { endFrame - firstFrame }

    func duration(_ scale: Double) -> Int {
        let length = max(1, Int(ceil((Double(visibleFrames) - 0.5) / scale)))
        guard startTick >= 0, startTick <= 1024 * MIDIMeter.maxBarTicks else { return length }
        if length > 1, frame(at: startTick + length - 1, scale: scale) >= endFrame { return length - 1 }
        return frame(at: startTick + length, scale: scale) < endFrame ? length + 1 : length
    }

    func frame(at tick: Int, scale: Double) -> Int64 {
        firstFrame + Int64((Double(tick) * scale).rounded()) - Int64((Double(startTick) * scale).rounded())
    }

    enum Edit { case move, left, right }

    func edited(_ edit: Edit, by delta: Int, scale: Double, frames: Int64, bars: Int, minimum: Int,
                meter: MIDIMeter = .common) -> Self {
        var result = self
        let limit = bars * meter.barTicks
        let duration = duration(scale)
        let keep = min(duration, max(1, minimum))
        switch edit {
        case .move:
            guard duration <= limit else { return self }
            result.startTick = min(limit - duration, max(0, startTick + delta))
        case .left:
            let available = Int((Double(firstFrame) / scale).rounded())
            let shift = min(duration - keep, max(-min(startTick, available), delta))
            result.startTick += shift
            result.firstFrame = max(0, frame(at: result.startTick, scale: scale))
        case .right:
            let length = min(limit - startTick, max(keep, duration + delta))
            guard length != duration else { return self }
            result.endFrame = min(frames, frame(at: startTick + length, scale: scale))
        }
        guard result.firstFrame < result.endFrame, result.startTick + result.duration(scale) <= limit else { return self }
        return result
    }
}

extension MIDIComposition {
    var soloing: Bool { tracks.contains(where: \.solo) || stems.contains(where: \.solo) }
    var hasAudibleContent: Bool {
        !audibleTracks.isEmpty || stems.contains { !$0.regions.isEmpty && !$0.muted && (!soloing || $0.solo) }
    }

    func requiredBars(at tempo: Int) -> Int {
        let unit = meter.barTicks
        let audioEnd = stems.compactMap { stem in
            stem.regions.map { $0.startTick + $0.duration(stem.framesPerTick(tempo)) }.max()
        }.max() ?? 0
        let performanceEnd = tracks.compactMap { $0.performance?.sections.last?.ticks.upperBound }.max() ?? 0
        let end = max(audioEnd, performanceEnd, chords.last?.endTick ?? 0, (keyChanges.last?.tick ?? 0) + 1)
        return max(tracks.map(\.length).max() ?? 1, (end + unit - 1) / unit)
    }

    enum AudioAction { case split(Int), duplicate, restore, delete }

    @discardableResult
    mutating func editAudio(_ id: UUID, _ action: AudioAction) throws -> UUID? {
        guard let lane = stems.firstIndex(where: { $0.regions.contains { $0.id == id } }),
              let index = stems[lane].regions.firstIndex(where: { $0.id == id }) else { return nil }
        var stem = stems[lane]
        let scale = stem.framesPerTick(bpm)
        var part = stem.regions[index]
        var selection: UUID? = id
        switch action {
        case .split(let tick):
            let cut = part.frame(at: tick, scale: scale)
            guard cut > part.firstFrame, cut < part.endFrame else { return id }
            stem.regions[index].endFrame = cut
            part.firstFrame = cut
            part.startTick = tick
            part.id = UUID()
            stem.regions.insert(part, at: index + 1)
            selection = part.id
        case .duplicate:
            part.startTick += part.duration(scale)
            for next in stem.regions.sorted(by: { $0.startTick < $1.startTick }) {
                if next.startTick >= part.startTick + part.duration(scale) { break }
                part.startTick = max(part.startTick, next.startTick + next.duration(scale))
            }
            part.id = UUID()
            stem.regions.append(part)
            selection = part.id
        case .restore:
            part.startTick = max(0, part.startTick - Int((Double(part.firstFrame) / scale).rounded()))
            part.firstFrame = 0
            part.endFrame = stem.frames
            stem.regions[index] = part
        case .delete:
            stem.regions.remove(at: index)
            selection = nil
        }
        guard stem.isValid(bpm: bpm, bars: 1024, meter: meter) else { throw AudioStem.Failure.tooLong }
        stems[lane] = stem
        bars = max(bars, requiredBars(at: bpm))
        return selection
    }

    mutating func addStems(_ incoming: [AudioStem], replacing id: UUID? = nil) throws {
        var song = self
        if let id {
            guard let index = stems.firstIndex(where: { $0.id == id }), var replacement = incoming.first else {
                throw MIDIProject.Failure.invalid
            }
            let old = stems[index]
            replacement.id = old.id
            let ratio = replacement.rate / old.rate
            replacement.regions = try old.regions.map { part in
                let start = Int64((Double(part.firstFrame) * ratio).rounded())
                let end = part.endFrame == old.frames ? replacement.frames :
                    min(replacement.frames, Int64((Double(part.endFrame) * ratio).rounded()))
                guard start < end else { throw AudioStem.Failure.unsupported(replacement.name) }
                return AudioRegion(id: part.id, startTick: part.startTick, firstFrame: start, endFrame: end)
            }
            replacement.volume = old.volume
            replacement.pan = old.pan
            replacement.equalizer = old.equalizer
            replacement.muted = old.muted
            replacement.solo = old.solo
            song.stems[index] = replacement
        } else {
            song.stems += incoming
        }
        guard song.stems.allSatisfy({ $0.isValid(bpm: bpm, bars: 1024, meter: meter) }) else { throw AudioStem.Failure.tooLong }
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
    private let phase: Int64

    init?(_ stem: AudioStem, region: AudioRegion, in engine: AVAudioEngine, bpm: Int, origin: Int, end: Int, loop: Bool, levels: MixerLevels?, elapsedTicks: Double) throws {
        let framesPerTick = stem.rate * 60 / Double(bpm * MIDIComposition.ticksPerBeat)
        let start = Int64((Double(region.startTick - origin) * framesPerTick).rounded())
        let length = Double(end - origin) * framesPerTick
        let limit = Int64(length.rounded())
        phase = min(limit, Int64((elapsedTicks * framesPerTick).rounded()))
        let delay = max(0, start)
        let offset = region.firstFrame + max(0, -start)
        let count = min(region.endFrame - offset, limit - delay)
        guard count > 0, loop || delay + count > phase else { return nil }
        self.id = stem.id
        self.rate = stem.rate
        self.delay = delay
        self.offset = offset
        self.count = UInt32(count)
        self.file = try stem.open()
        self.cycleFrames = loop && length > stem.rate * 2 ? length : nil
        engine.attach(node)
        engine.connect(node, to: levels?.destination(stem.id, in: engine) ?? engine.mainMixerNode, format: file.processingFormat)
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
                // Rotate the buffer so the first output sample matches the current cycle phase.
                let destination = Int((delay + limit - phase) % limit)
                let first = min(Int(segment.frameLength), Int(limit) - destination)
                channels[channel].advanced(by: destination).update(from: input[channel], count: first)
                if first < segment.frameLength {
                    channels[channel].update(from: input[channel].advanced(by: first), count: Int(segment.frameLength) - first)
                }
            }
            node.scheduleBuffer(buffer, at: nil, options: .loops)
        } else {
            enqueue()
            if loop { enqueue() }
        }
        node.prepare(withFrameCount: 4096)
    }

    private func enqueue() {
        let frame = delay + Int64((Double(scheduled) * (cycleFrames ?? 0)).rounded()) - phase
        scheduled += 1
        let skip = max(0, -frame)
        guard skip < count else { return }
        node.scheduleSegment(file, startingFrame: offset + skip, frameCount: count - UInt32(skip),
                             at: AVAudioTime(sampleTime: max(0, frame), atRate: rate))
    }

    func refill() {
        guard let cycleFrames, let render = node.lastRenderTime,
              let time = node.playerTime(forNodeTime: render) else { return }
        while Double(scheduled - 1) * cycleFrames <= Double(time.sampleTime + phase) { enqueue() }
    }

    static func attach(to engine: AVAudioEngine, song: MIDIComposition, origin: Int = 0,
                       cycle: Range<Int>? = nil, levels: MixerLevels? = nil, elapsedTicks: Double = 0) throws -> [StemPlayer] {
        let players = try song.stems.flatMap { stem in
            try stem.playbackRegions(bpm: song.bpm).compactMap { region in
                try StemPlayer(stem, region: region, in: engine, bpm: song.bpm, origin: cycle?.lowerBound ?? origin,
                               end: cycle?.upperBound ?? song.endTick, loop: cycle != nil, levels: levels, elapsedTicks: elapsedTicks)
            }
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
