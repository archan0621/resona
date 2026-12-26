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
    var trackColor: TrackColor?
    var trackNotes: String?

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
            $0.envelope?.isValid(frames: frames) != false &&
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
            if let last = result.last, last.endFrame == region.firstFrame, last.envelope == region.envelope,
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
    struct PeakNormalization: Sendable {
        let peakDB: Double
        let targetDB: Double
        let gainDB: Float
        var resultDB: Double { peakDB + Double(gainDB) }
        var limited: Bool { abs(resultDB - targetDB) > 0.001 }
    }

    enum NormalizationError: LocalizedError {
        case invalidTarget, invalidAudio, silent, overload, invalidThreshold

        var errorDescription: String? {
            switch self {
            case .invalidThreshold: "Choose a silence threshold between −96 and 0 dBFS."
            case .invalidTarget: "Choose a sample peak between −36 and 0 dBFS."
            case .invalidAudio: "The selected audio could not be measured. Check the linked file and region boundaries."
            case .silent: "There is no signal in this region after fades."
            case .overload: "This signal exceeds full scale even at minimum region gain."
            }
        }
    }

    /// Measure every decoded sample after fades, before existing clip gain or channel processing.
    func normalization(for region: AudioRegion, targetDB: Double) async throws -> PeakNormalization {
        try Task.checkCancellation()
        guard (-36...0).contains(targetDB) else { throw NormalizationError.invalidTarget }
        let peak = try await measure(region, threshold: nil).peak
        guard peak > 0 else { throw NormalizationError.silent }
        let db = 20 * log10(Double(peak))
        guard db <= 60 else { throw NormalizationError.overload }
        let gain = Float(min(12, max(-60, targetDB - db)))
        return PeakNormalization(peakDB: db, targetDB: targetDB, gainDB: gain)
    }

    /// Read raw source samples so later changes to gain or fades cannot change the cut points.
    func signalRange(for region: AudioRegion, thresholdDB: Double) async throws -> Range<Int64>? {
        guard (-96...0).contains(thresholdDB) else { throw NormalizationError.invalidThreshold }
        let threshold = Float(pow(10, thresholdDB / 20))
        let result = try await measure(region, threshold: threshold)
        return result.first < result.end ? result.first..<result.end : nil
    }

    private struct Measurement: Sendable {
        var peak: Float = 0
        var first = Int64.max
        var end: Int64 = 0
    }

    private func measure(_ region: AudioRegion, threshold: Float?) async throws -> Measurement {
        try await scan(region, into: Measurement()) { result, buffer, offset, channels in
            if threshold == nil { region.envelope?.apply(to: buffer, at: offset) }
            for c in 0..<Int(buffer.format.channelCount) {
                let samples = channels[c]
                for frame in 0..<Int(buffer.frameLength) {
                    let value = abs(samples[frame])
                    guard value.isFinite else { throw NormalizationError.invalidAudio }
                    if let threshold {
                        if value >= threshold {
                            let position = offset + Int64(frame)
                            result.first = min(result.first, position)
                            result.end = max(result.end, position + 1)
                        }
                    } else {
                        result.peak = max(result.peak, value)
                    }
                }
            }
        }
    }

    private func scan<Result: Sendable>(_ region: AudioRegion, into initial: Result,
        read: @Sendable @escaping (inout Result, AVAudioPCMBuffer, Int64,
                                  UnsafePointer<UnsafeMutablePointer<Float>>) throws -> Void
    ) async throws -> Result {
        try Task.checkCancellation()
        guard region.firstFrame >= 0, region.firstFrame < region.endFrame,
              region.endFrame <= frames, region.envelope?.isValid(frames: frames) != false else {
            throw NormalizationError.invalidAudio
        }
        let work = Task.detached(priority: .userInitiated) { () throws -> Result in
            try Task.checkCancellation()
            let file = try open()
            let format = file.processingFormat
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16384),
                  let channels = buffer.floatChannelData else { throw NormalizationError.invalidAudio }
            var offset = region.firstFrame
            file.framePosition = offset
            var result = initial
            while offset < region.endFrame {
                try Task.checkCancellation()
                let count = min(region.endFrame - offset, Int64(buffer.frameCapacity))
                try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
                guard buffer.frameLength > 0 else { throw NormalizationError.invalidAudio }
                try read(&result, buffer, offset, channels)
                offset += Int64(buffer.frameLength)
            }
            return result
        }
        return try await withTaskCancellationHandler {
            let result = try await work.value
            try Task.checkCancellation()
            return result
        } onCancel: { work.cancel() }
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
        trackColor = try data.decodeIfPresent(TrackColor.self, forKey: .trackColor)
        trackNotes = try data.decodeIfPresent(String.self, forKey: .trackNotes)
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

/// Source-frame anchors preserve the sound of an existing fade across splits, seeks and loops.
struct AudioEnvelope: Codable, Equatable, Sendable {
    var gainDB: Float = 0
    var fadeIn: Range<Int64>?
    var fadeOut: Range<Int64>?

    // Only fade edges are decoded ahead of playback. Keep their memory bounded at high rates.
    static let maximumFrames: Int64 = 960_000

    func isValid(frames: Int64) -> Bool {
        guard (-60...12).contains(gainDB) else { return false }
        return [fadeIn, fadeOut].compactMap { $0 }.allSatisfy {
            $0.lowerBound >= 0 && $0.upperBound <= frames && !$0.isEmpty &&
            $0.upperBound - $0.lowerBound <= Self.maximumFrames
        }
    }

    func factor(at frame: Int64) -> Float {
        var amplitude: Float = 1
        if let fadeIn, frame < fadeIn.upperBound {
            amplitude *= Float(max(0, frame - fadeIn.lowerBound)) / Float(max(1, fadeIn.count - 1))
        }
        if let fadeOut, frame >= fadeOut.lowerBound {
            amplitude *= Float(max(0, fadeOut.upperBound - 1 - frame)) / Float(max(1, fadeOut.count - 1))
        }
        return amplitude
    }

    func apply(to buffer: AVAudioPCMBuffer, at start: Int64) {
        guard let channels = buffer.floatChannelData, fadeIn != nil || fadeOut != nil else { return }
        for i in 0..<Int(buffer.frameLength) {
            let value = factor(at: start + Int64(i))
            for c in 0..<Int(buffer.format.channelCount) { channels[c][i] *= value }
        }
    }
}

struct AudioRegion: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var startTick: Int
    var firstFrame: Int64
    var endFrame: Int64
    var envelope: AudioEnvelope?
    var visibleFrames: Int64 { endFrame - firstFrame }

    func fadeFrames(leading: Bool) -> Int64 {
        let range = leading ? envelope?.fadeIn : envelope?.fadeOut
        return Int64(range?.clamped(to: firstFrame..<endFrame).count ?? 0)
    }

    mutating func setFade(leading: Bool, frames: Int64) {
        var value = envelope ?? AudioEnvelope()
        let size = min(visibleFrames, AudioEnvelope.maximumFrames, max(0, frames))
        if leading { value.fadeIn = size > 0 ? firstFrame..<(firstFrame + size) : nil }
        else { value.fadeOut = size > 0 ? (endFrame - size)..<endFrame : nil }
        envelope = value == AudioEnvelope() ? nil : value
    }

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

    func trimmingSilence(around signal: Range<Int64>, padding: Int64, grid: AudioFrameGrid) -> Self {
        guard !signal.isEmpty, signal.lowerBound >= firstFrame, signal.upperBound <= endFrame else { return self }
        let pad = min(visibleFrames, max(0, padding))
        let lead = max(0, signal.lowerBound - firstFrame - pad)
        var result = self
        // Round the leading cut outward to a musical tick. Keeping the same absolute
        // source offset also keeps fades and transients in sync across tempo changes.
        if lead > 0 {
            result.startTick = max(startTick, grid.firstTick(reaching: grid.frame(at: startTick) + lead + 1) - 1)
            result.firstFrame = frame(at: result.startTick, grid: grid)
        }
        result.endFrame = min(endFrame, signal.upperBound + pad)
        return result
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
        if edit != .move, result != self {
            result.setFade(leading: true, frames: fadeFrames(leading: true))
            result.setFade(leading: false, frames: fadeFrames(leading: false))
        }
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
        return max(sections.last?.end ?? 0, tracks.map(\.length).max() ?? 1, meter.bars(covering: end))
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
            for leading in [true, false] {
                part.setFade(leading: leading, frames: stem.regions[index].fadeFrames(leading: leading))
            }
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
                var result = AudioRegion(id: part.id, startTick: part.startTick, firstFrame: start, endFrame: end)
                result.envelope = part.envelope
                if ratio != 1 || replacement.frames != old.frames {
                    for leading in [true, false] {
                        let length = Double(part.fadeFrames(leading: leading)) * ratio
                        result.setFade(leading: leading, frames: Int64(length.rounded()))
                    }
                }
                return result
            }
            replacement.volume = old.volume
            replacement.pan = old.pan
            replacement.equalizer = old.equalizer
            replacement.muted = old.muted
            replacement.solo = old.solo
            replacement.trackColor = old.trackColor
            replacement.trackNotes = old.trackNotes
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
    private var trim: AVAudioUnitEQ?
    private var edges: [(frames: Range<Int64>, buffer: AVAudioPCMBuffer)] = []
    private var initialEdge: (frame: Int64, buffer: AVAudioPCMBuffer)?

    func detach(from engine: AVAudioEngine) {
        engine.detach(node)
        if let trim { engine.detach(trim) }
    }

    init?(_ stem: AudioStem, region: AudioRegion, in engine: AVAudioEngine, tempoMap: MIDITempoMap, origin: Int, end: Int, loop: Bool, levels: MixerLevels?, elapsedTicks: Double) throws {
        let grid = AudioFrameGrid(rate: stem.rate, tempoMap: tempoMap)
        // Region edits use rounded absolute source frames. Subtract the same
        // rounded origin on every player so a cut cannot gain or lose a sample.
        let zero = grid.frame(at: origin)
        let start = grid.frame(at: region.startTick) - zero
        let elapsed = grid.frames(at: Double(origin) + elapsedTicks)
        // Keep the musical period independent of the start tick's rounding.
        let length = grid.frames(at: Double(end)) - grid.frames(at: Double(origin))
        let limit = loop ? Int64(length.rounded()) : grid.frame(at: end) - zero
        phase = max(0, min(limit, Int64(elapsed.rounded()) - zero))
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
        let format = file.processingFormat
        let destination = levels?.destination(stem.id, in: engine) ?? engine.mainMixerNode
        engine.attach(node)
        if let gain = region.envelope?.gainDB, gain != 0 {
            let unit = AVAudioUnitEQ(numberOfBands: 1)
            unit.bands[0].bypass = true
            unit.globalGain = gain
            engine.attach(unit)
            engine.connect(node, to: unit, format: format)
            engine.connect(unit, to: destination, format: format)
            trim = unit
        } else {
            engine.connect(node, to: destination, format: format)
        }
        if loop && cycleFrames == nil {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(limit)),
                  let segment = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: self.count),
                  let channels = buffer.floatChannelData, let input = segment.floatChannelData else {
                throw MIDIComposerError.renderingFailed
            }
            file.framePosition = offset
            try file.read(into: segment, frameCount: self.count)
            region.envelope?.apply(to: segment, at: offset)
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
            if let envelope = region.envelope {
                do { try prepareEdges(envelope) }
                catch { detach(from: engine); throw error }
            }
            enqueue()
            if loop { enqueue() }
        }
        node.prepare(withFrameCount: 4096)
    }

    /// Leave the body streamed from disk and reuse the processed edge buffers for long cycles.
    private func prepareEdges(_ envelope: AudioEnvelope) throws {
        let span = offset..<(offset + Int64(count))
        let ranges = [envelope.fadeIn, envelope.fadeOut].compactMap { $0?.clamped(to: span) }
            .filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
        var cursor = offset
        func read(_ range: Range<Int64>) throws -> AVAudioPCMBuffer {
            let size = AVAudioFrameCount(range.count)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: size) else {
                throw MIDIComposerError.renderingFailed
            }
            file.framePosition = range.lowerBound
            try file.read(into: buffer, frameCount: size)
            guard buffer.frameLength == size else { throw MIDIComposerError.renderingFailed }
            envelope.apply(to: buffer, at: range.lowerBound)
            return buffer
        }
        let seek = offset + max(0, phase - delay)
        for range in ranges {
            guard range.upperBound > cursor else { continue }
            let portion = max(cursor, range.lowerBound)..<range.upperBound
            if cycleFrames != nil || seek <= portion.lowerBound {
                edges.append((portion, try read(portion)))
            }
            if portion.contains(seek), seek > portion.lowerBound {
                let clipped = seek..<portion.upperBound
                if cycleFrames != nil { initialEdge = (seek, try read(clipped)) }
                else { edges.append((clipped, try read(clipped))) }
            }
            cursor = portion.upperBound
        }
    }

    private func enqueue() {
        let frame = delay + Int64((Double(scheduled) * (cycleFrames ?? 0)).rounded()) - phase
        scheduled += 1
        let skip = max(0, -frame)
        guard skip < count else { return }
        var cursor = offset + skip
        func time() -> AVAudioTime { AVAudioTime(sampleTime: frame + cursor - offset, atRate: rate) }
        func stream(to end: Int64) {
            if cursor < end {
                node.scheduleSegment(file, startingFrame: cursor, frameCount: UInt32(end - cursor), at: time())
                cursor = end
            }
        }
        for edge in edges where cursor < edge.frames.upperBound {
            stream(to: edge.frames.lowerBound)
            if let initialEdge, initialEdge.frame == cursor {
                node.scheduleBuffer(initialEdge.buffer, at: time(), options: [])
                self.initialEdge = nil
            } else {
                node.scheduleBuffer(edge.buffer, at: time(), options: [])
            }
            cursor = edge.frames.upperBound
        }
        stream(to: offset + Int64(count))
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

extension AudioStem {
    struct Transient: Sendable {
        let frame: Int64
        let peak: Float
        let previous: Float
    }

    private struct TransientDetector: Sendable {
        var events = [Transient]()
        var remaining = 0
        var held: Float = 0
        var peak: Float = 0
        var onset: Int64?

        // Compare each 4 ms window with a decaying peak from earlier windows.
        // Keep the first rising sample, so the attack belongs to the new slice.
        mutating func observe(_ value: Float, at frame: Int64, window: Int, final: Bool) throws {
            if remaining == 0 { remaining = window }
            if onset == nil, value >= 0.001, value > held * 1.4 { onset = frame }
            peak = max(peak, value)
            remaining -= 1
            guard remaining == 0 || final else { return }
            if let onset {
                guard events.count < 65_536 else { throw TransientError.tooDense }
                events.append(Transient(frame: onset, peak: peak, previous: held))
            }
            held = max(peak, held * 0.84)
            peak = 0
            onset = nil
        }
    }

    enum TransientError: LocalizedError {
        case tooDense
        var errorDescription: String? { "Too many attacks to analyze at once. Split the region into shorter sections." }
    }

    func transients(for region: AudioRegion) async throws -> [Transient] {
        let window = max(1, Int((rate * 0.004).rounded()))
        return try await scan(region, into: TransientDetector()) { detector, buffer, offset, channels in
            let stereo = buffer.format.channelCount == 2
            for index in 0..<Int(buffer.frameLength) {
                let left = abs(channels[0][index])
                let right = stereo ? abs(channels[1][index]) : 0
                guard left.isFinite, right.isFinite else { throw NormalizationError.invalidAudio }
                let frame = offset + Int64(index)
                try detector.observe(max(left, right), at: frame, window: window, final: frame + 1 == region.endFrame)
            }
        }.events
    }

    /// Replace exactly one region in a single document mutation, retaining its first ID.
    mutating func splitAtTransients(_ region: AudioRegion, ticks: [Int], grid: AudioFrameGrid) {
        guard let index = regions.firstIndex(of: region), !ticks.isEmpty,
              ticks.count <= AudioRegion.maximumTransientCuts else { return }
        var parts = [AudioRegion]()
        var tail = region
        let end = region.startTick + region.duration(grid)
        for tick in ticks {
            guard tick > tail.startTick, tick < end else { return }
            let frame = region.frame(at: tick, grid: grid)
            guard frame > tail.firstFrame, frame < region.endFrame else { return }
            var part = tail
            part.endFrame = frame
            parts.append(part)
            tail.id = UUID()
            tail.startTick = tick
            tail.firstFrame = frame
        }
        parts.append(tail)
        regions.replaceSubrange(index...index, with: parts)
    }
}

extension AudioRegion {
    static let maximumTransientCuts = 512

    func transientCuts(_ events: [AudioStem.Transient], sensitivity: Double,
                       separationFrames: Int64, grid: AudioFrameGrid) -> [Int] {
        guard (0...100).contains(sensitivity), separationFrames > 0 else { return [] }
        let floor = Float(pow(10, (-12 - 0.48 * sensitivity) / 20))
        let rise = Float(pow(10, (15 - 0.12 * sensitivity) / 20))
        let origin = grid.frame(at: startTick) - firstFrame
        var last = firstFrame
        var ticks = [Int]()
        for event in events where event.peak >= floor && event.peak >= event.previous * rise {
            guard event.frame >= firstFrame, event.frame < endFrame else { continue }
            let tick = grid.firstTick(reaching: origin + event.frame + 1) - 1
            let cut = frame(at: tick, grid: grid)
            guard cut - last >= separationFrames, endFrame - cut >= separationFrames else { continue }
            ticks.append(tick)
            if ticks.count > Self.maximumTransientCuts { break }
            last = cut
        }
        return ticks
    }
}
