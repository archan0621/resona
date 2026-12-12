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

    fileprivate func includedInMix(soloing: Bool) -> Bool {
        !muted && (!soloing || solo)
    }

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
        isValid(tempoMap: MIDITempoMap(bpm: bpm, events: []), bars: bars, meter: meter)
    }

    func isValid(tempoMap: MIDITempoMap, bars: Int, meter: MIDIMeter = .common) -> Bool {
        guard (1...Int64(UInt32.max)).contains(frames), (1...768000).contains(rate),
              !bookmark.isEmpty, (1...4096).contains(peaks.count),
              equalizer?.valid != false, (0...1).contains(volume), (-1...1).contains(pan),
              Set(regions.map(\.id)).count == regions.count else { return false }
        let grid = AudioFrameGrid(rate: rate, tempoMap: tempoMap)
        let limit = meter.tick(atBar: bars)
        return regions.allSatisfy {
            $0.firstFrame >= 0 && $0.endFrame <= frames && $0.firstFrame < $0.endFrame &&
            (0..<limit).contains($0.startTick) && $0.startTick <= limit - $0.duration(grid)
        }
    }

    func matchesTimeline(_ other: Self) -> Bool {
        id == other.id && bookmark == other.bookmark && regions == other.regions
    }

    // Keep one decoder and sample-rate converter across an unedited cut.
    func playbackRegions(bpm: Int) -> [AudioRegion] {
        playbackRegions(tempoMap: MIDITempoMap(bpm: bpm, events: []))
    }

    func playbackRegions(tempoMap: MIDITempoMap) -> [AudioRegion] {
        let grid = AudioFrameGrid(rate: rate, tempoMap: tempoMap)
        var result = [AudioRegion]()
        for region in regions.sorted(by: { $0.startTick < $1.startTick }) {
            if let last = result.last, last.endFrame == region.firstFrame,
               last.frame(at: region.startTick, grid: grid) == region.firstFrame {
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

/// Convert musical positions to the source sample clock. Round absolute positions
/// before subtracting so adjacent edits share the same cut frame.
struct AudioFrameGrid {
    private let rate: Double
    private let tempoMap: MIDITempoMap?

    init(rate: Double, tempoMap: MIDITempoMap) {
        self.rate = rate
        self.tempoMap = tempoMap
    }

    init(framesPerTick: Double) {
        rate = framesPerTick
        tempoMap = nil
    }

    func frames(at tick: Double) -> Double {
        (tempoMap?.seconds(at: tick) ?? tick) * rate
    }

    func frame(at tick: Int) -> Int64 {
        Int64(frames(at: Double(tick)).rounded())
    }

    func tick(at frame: Double) -> Double {
        tempoMap?.tick(at: frame / rate) ?? frame / rate
    }

    // Allow for floating-point error at half-sample boundaries.
    func firstTick(reaching target: Int64) -> Int {
        let estimate = Int(ceil(tick(at: Double(target) - 0.5)))
        if frame(at: estimate - 1) >= target { return estimate - 1 }
        return frame(at: estimate) < target ? estimate + 1 : estimate
    }
}

struct AudioRegion: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var startTick: Int
    var firstFrame: Int64
    var endFrame: Int64
    var visibleFrames: Int64 { endFrame - firstFrame }

    func duration(_ scale: Double) -> Int { duration(AudioFrameGrid(framesPerTick: scale)) }

    func duration(_ grid: AudioFrameGrid) -> Int {
        max(1, grid.firstTick(reaching: grid.frame(at: startTick) + visibleFrames) - startTick)
    }

    func frame(at tick: Int, grid: AudioFrameGrid) -> Int64 {
        firstFrame + grid.frame(at: tick) - grid.frame(at: startTick)
    }

    func untrimmedStart(_ grid: AudioFrameGrid) -> Int {
        max(0, Int(grid.tick(at: Double(grid.frame(at: startTick) - firstFrame)).rounded()))
    }

    enum Edit { case move, left, right }

    func edited(_ edit: Edit, by delta: Int, scale: Double, frames: Int64, bars: Int, minimum: Int,
                meter: MIDIMeter = .common) -> Self {
        edited(edit, by: delta, grid: AudioFrameGrid(framesPerTick: scale), frames: frames,
               bars: bars, minimum: minimum, meter: meter)
    }

    func edited(_ edit: Edit, by delta: Int, grid: AudioFrameGrid, frames: Int64, bars: Int,
                minimum: Int, meter: MIDIMeter = .common) -> Self {
        var result = self
        let limit = meter.tick(atBar: bars)
        let duration = duration(grid)
        let keep = min(duration, max(1, minimum))
        switch edit {
        case .move:
            let latestFrame = grid.frame(at: limit) - visibleFrames
            guard latestFrame >= 0 else { return self }
            let latestTick = grid.firstTick(reaching: latestFrame + 1) - 1
            result.startTick = min(latestTick, max(0, startTick + delta))
        case .left:
            result.startTick = min(startTick + duration - keep, max(untrimmedStart(grid), startTick + delta))
            result.firstFrame = max(0, frame(at: result.startTick, grid: grid))
        case .right:
            let length = min(limit - startTick, max(keep, duration + delta))
            guard length != duration else { return self }
            result.endFrame = min(frames, frame(at: startTick + length, grid: grid))
        }
        guard result.firstFrame < result.endFrame, result.startTick + result.duration(grid) <= limit else { return self }
        return result
    }
}

extension MIDIComposition {
    var soloing: Bool { tracks.contains(where: \.solo) || stems.contains(where: \.solo) }
    var hasAudibleContent: Bool {
        let soloing = self.soloing
        return !audibleTracks.isEmpty || stems.contains { !$0.regions.isEmpty && $0.includedInMix(soloing: soloing) }
    }

    func requiredBars(at tempo: Int) -> Int {
        let map = tempo == bpm ? tempoMap : MIDITempoMap(bpm: tempo, events: tempoEvents.filter { $0.tick > 0 })
        let audioEnd = stems.compactMap { stem in
            let grid = AudioFrameGrid(rate: stem.rate, tempoMap: map)
            return stem.regions.map { $0.startTick + $0.duration(grid) }.max()
        }.max() ?? 0
        let performanceEnd = tracks.compactMap { $0.performance?.sections.last?.ticks.upperBound }.max() ?? 0
        let end = max(audioEnd, performanceEnd, chords.last?.endTick ?? 0,
                      (markers.last?.tick ?? 0) + 1, (keyChanges.last?.tick ?? 0) + 1,
                      (tempoEvents.last?.tick ?? 0) + 1, (meter.changes.last?.tick ?? 0) + 1)
        return max(tracks.map(\.length).max() ?? 1, meter.bars(covering: end))
    }

    enum AudioAction { case split(Int), duplicate, restore, delete }

    @discardableResult
    mutating func editAudio(_ id: UUID, _ action: AudioAction) throws -> UUID? {
        guard let lane = stems.firstIndex(where: { $0.regions.contains { $0.id == id } }),
              let index = stems[lane].regions.firstIndex(where: { $0.id == id }) else { return nil }
        var stem = stems[lane]
        let map = tempoMap
        let grid = AudioFrameGrid(rate: stem.rate, tempoMap: map)
        var part = stem.regions[index]
        var selection: UUID? = id
        switch action {
        case .split(let tick):
            guard tick > part.startTick, tick < endTick else { return id }
            let cut = part.frame(at: tick, grid: grid)
            guard cut > part.firstFrame, cut < part.endFrame else { return id }
            stem.regions[index].endFrame = cut
            part.firstFrame = cut
            part.startTick = tick
            part.id = UUID()
            stem.regions.insert(part, at: index + 1)
            selection = part.id
        case .duplicate:
            part.startTick += part.duration(grid)
            for next in stem.regions.sorted(by: { $0.startTick < $1.startTick }) {
                if next.startTick >= part.startTick + part.duration(grid) { break }
                part.startTick = max(part.startTick, next.startTick + next.duration(grid))
            }
            part.id = UUID()
            stem.regions.append(part)
            selection = part.id
        case .restore:
            part.startTick = part.untrimmedStart(grid)
            part.firstFrame = 0
            part.endFrame = stem.frames
            stem.regions[index] = part
        case .delete:
            stem.regions.remove(at: index)
            selection = nil
        }
        guard stem.isValid(tempoMap: map, bars: 1024, meter: meter) else { throw AudioStem.Failure.tooLong }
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
        let map = tempoMap
        guard song.stems.allSatisfy({ $0.isValid(tempoMap: map, bars: 1024, meter: meter) }) else { throw AudioStem.Failure.tooLong }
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

    init?(_ stem: AudioStem, region: AudioRegion, in engine: AVAudioEngine, tempoMap: MIDITempoMap, origin: Int, end: Int, loop: Bool, levels: MixerLevels?, elapsedTicks: Double) throws {
        let grid = AudioFrameGrid(rate: stem.rate, tempoMap: tempoMap)
        let zero = grid.frames(at: Double(origin))
        let start = Int64((grid.frames(at: Double(region.startTick)) - zero).rounded())
        let length = grid.frames(at: Double(end)) - zero
        let limit = Int64(length.rounded())
        let elapsed = grid.frames(at: Double(origin) + elapsedTicks) - zero
        phase = max(0, min(limit, Int64(elapsed.rounded())))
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
        let map = song.tempoMap
        // Live players must remain ready for mute and solo changes. A fixed bounce
        // can skip excluded sources before resolving bookmarks or opening files.
        let soloing = song.soloing
        let stems = levels?.offline == true ? song.stems.filter { $0.includedInMix(soloing: soloing) } : song.stems
        let players = try stems.flatMap { stem in
            try stem.playbackRegions(tempoMap: map).compactMap { region in
                try StemPlayer(stem, region: region, in: engine, tempoMap: map, origin: cycle?.lowerBound ?? origin,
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
            player.node.volume = stem.includedInMix(soloing: soloing) ? stem.volume : 0
            player.node.pan = stem.pan
        }
    }
}
