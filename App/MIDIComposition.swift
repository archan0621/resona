import AVFoundation
import Combine
import Foundation

struct MIDINote: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var pitch: Int {
        didSet { if pitch != oldValue { originalPitch = nil } }
    }
    var startTick: Int {
        didSet { if startTick != oldValue { originalTick = nil } }
    }
    var durationTicks: Int = 480 {
        didSet { if durationTicks != oldValue { originalTick = nil } }
    }
    var velocity: Int = 96
    var originalPitch: Int?
    var originalTick: Int?
    var muted: Bool?
    var isMuted: Bool {
        get { muted == true }
        set { muted = newValue ? true : nil }
    }

    func matchesExceptMute(_ other: MIDINote) -> Bool {
        var copy = self
        copy.muted = other.muted
        return copy == other
    }

    static func name(_ pitch: Int) -> String {
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        return "\(names[pitch % 12])\(pitch / 12 - 1)"
    }
}

struct MIDITrack: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var notes: [MIDINote] = [] {
        didSet {
            if accompaniment != nil && !notes.elementsEqual(oldValue, by: { $0.matchesExceptMute($1) }) {
                accompaniment = nil
            }
            if session != nil && notes != oldValue { session = nil }
            reconcileRegions()
        }
    }
    var name: String?
    var trackColor: TrackColor?
    var trackNotes: String?
    var title: String { name ?? instrument }

    mutating func rename(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        name = cleaned.isEmpty ? nil : String(cleaned.prefix(128))
    }

    var regionBars: Int?
    var regionLayout: [MIDIRegion]? {
        didSet {
            if regionLayout != oldValue {
                if accompaniment != nil { accompaniment = nil }
                if session != nil, oldValue?.count != 1 || regionLayout?.count != 1 ||
                    oldValue?.first?.id != regionLayout?.first?.id ||
                    oldValue?.first?.ticks != regionLayout?.first?.ticks ||
                    regionLayout?.first?.loopPeriod != nil {
                    session = nil
                }
            }
        }
    }
    var accompaniment: Accompaniment? {
        didSet { if accompaniment == nil { performance = nil } }
    }
    var performance: PerformanceMap?
    var session: SessionSettings?
    var program: UInt8 = 0
    var drums = false {
        didSet { if drums { accompaniment = nil } }
    }
    var variation: UInt8?
    var customPatch: SoundBankPatch?
    var muted = false
    var solo = false
    var volume: Float = 1
    var pan: Float = 0
    var equalizer: ChannelEQ?
    var sourceChannel: UInt8?
    var controlEvents: [MIDIControlPoint]?
    // Track-local edits such as filling gaps need the owning project's bar length.
    var gridMeter: MIDIMeter?
    var meter: MIDIMeter {
        get { gridMeter ?? .common }
        set { gridMeter = newValue == .common ? nil : newValue }
    }

    func onGrid(_ value: MIDIMeter) -> MIDITrack {
        guard meter != value else { return self }
        var part = self
        if regionLayout == nil && !isPlaceholder {
            part.regionLayout = regions
            part.regionBars = nil
        }
        part.meter = value
        return part
    }

    static let voices: [(UInt8, String)] = [
        (0, "Grand Piano"), (4, "Electric Piano"), (19, "Church Organ"),
        (24, "Nylon Guitar"), (25, "Steel Guitar"), (27, "Clean Guitar"),
        (33, "Finger Bass"), (40, "Violin"), (48, "Strings"), (56, "Trumpet"),
        (65, "Alto Sax"), (73, "Flute"), (80, "Square Lead"), (89, "Warm Pad")
    ]
    var voice: MIDIInstrument? {
        if let customPatch { return customPatch.voice(program: program, drums: drums, bank: variation ?? 0) }
        return MIDIInstrument.lookup(program, drums: drums, bank: variation ?? 0)
    }
    var instrument: String { voice?.name ?? (drums ? "Drum Kit" : "GM \(Int(program) + 1)") }

    func clipped(to range: Range<Int>, including ids: Set<UUID>? = nil, includeMuted: Bool = false) -> [MIDINote] {
        let start = range.lowerBound
        let end = range.upperBound
        let events = ids != nil ? notes : (includeMuted ? expandedNotes : playbackNotes)
        return events.compactMap { note -> MIDINote? in
            if let ids, !ids.contains(note.id) || (!includeMuted && isSilenced(note)) { return nil }
            let noteStart = max(start, note.startTick)
            let noteEnd = min(end, note.startTick + note.durationTicks)
            guard noteStart < noteEnd else { return nil }
            var excerptNote = note
            excerptNote.startTick = noteStart - start
            excerptNote.durationTicks = noteEnd - noteStart
            return excerptNote
        }
    }

    var minimumBars: Int {
        let end = max(notes.map { $0.startTick + $0.durationTicks }.max() ?? 0, controls.last?.tick ?? 0)
        return max(1, meter.bars(covering: end))
    }
    var length: Int { max(minimumBars, regions.last?.range(in: meter).upperBound ?? 1) }

    var hasPlayingNotes: Bool {
        notes.contains { !isSilenced($0) }
    }

    var hasExportableMIDI: Bool {
        hasPlayingNotes || (!controls.isEmpty && !playbackControls.isEmpty)
    }
}

struct MIDIComposition: Codable, Equatable, Sendable {
    static let ticksPerBeat = 480
    static let ticksPerBar = ticksPerBeat * 4
    static let gridTicks = 120
    var bpm: Int {
        didSet {
            guard bpm != oldValue else { return }
            if tempoEvents.first?.tick == 0 { tempoEvents.removeFirst() }
            else { tempoMap = MIDITempoMap(bpm: bpm, events: tempoEvents) }
        }
    }
    var tempoEvents: [MIDITempoPoint] = [] {
        didSet { tempoMap = MIDITempoMap(bpm: bpm, events: tempoEvents) }
    }
    // Compiling a curve may create thousands of steps. Reuse the value across playhead redraws.
    private(set) var tempoMap: MIDITempoMap
    private enum CodingKeys: CodingKey {
        case bpm, tempoEvents, bars, meter, tracks, active, stems, outputVolume, outputEQ, chords, keyChanges, markers, sections, projectNotes
    }
    var bars: Int
    private(set) var meter: MIDIMeter
    var endTick: Int { meter.tick(atBar: bars) }
    var tracks: [MIDITrack] {
        didSet {
            for i in tracks.indices where tracks[i].meter != meter {
                tracks[i].meter = meter
            }
        }
    }
    var stems: [AudioStem] = []
    var keyChanges: [KeyChange] = []
    var markers: [MIDIMarker] = []
    var sections: [SongSection] = []
    var projectNotes: String?
    var chords: [ChordBlock] = [] {
        didSet {
            guard chords != oldValue, ChordBlock.valid(chords, limit: 1024 * MIDIMeter.maxBarTicks) else { return }
            for index in tracks.indices {
                if let pattern = tracks[index].accompaniment {
                    tracks[index].follow(chords, using: pattern)
                } else if tracks[index].session != nil {
                    tracks[index].followSessionChords(from: oldValue, to: chords)
                }
            }
        }
    }
    var outputVolume: Float = 1
    var outputEQ: ChannelEQ?
    var active = 0

    init(bpm: Int = 120, bars: Int = 16, notes: [MIDINote] = [], meter: MIDIMeter = .common) {
        self.meter = meter
        self.bpm = bpm
        tempoMap = MIDITempoMap(bpm: bpm, events: [])
        self.bars = bars
        tracks = [MIDITrack(notes: notes, gridMeter: meter == .common ? nil : meter)]
    }

    init(from decoder: Decoder) throws {
        enum Keys: CodingKey { case bpm, tempoEvents, bars, meter, tracks, active, notes, regionBars, stems, outputVolume, outputEQ, chords, keyChanges, markers, sections, projectNotes }
        let data = try decoder.container(keyedBy: Keys.self)
        meter = try data.decodeIfPresent(MIDIMeter.self, forKey: .meter) ?? .common
        outputEQ = try data.decodeIfPresent(ChannelEQ.self, forKey: .outputEQ)
        outputVolume = try data.decodeIfPresent(Float.self, forKey: .outputVolume) ?? 1
        stems = try data.decodeIfPresent([AudioStem].self, forKey: .stems) ?? []
        chords = try data.decodeIfPresent([ChordBlock].self, forKey: .chords) ?? []
        guard ChordBlock.valid(chords, limit: 1024 * MIDIMeter.maxBarTicks) else { throw MIDIProject.Failure.invalid }
        bpm = try data.decode(Int.self, forKey: .bpm)
        bars = try data.decode(Int.self, forKey: .bars)
        markers = try data.decodeIfPresent([MIDIMarker].self, forKey: .markers) ?? []
        sections = try data.decodeIfPresent([SongSection].self, forKey: .sections) ?? []
        projectNotes = try data.decodeIfPresent(String.self, forKey: .projectNotes)
        keyChanges = try data.decodeIfPresent([KeyChange].self, forKey: .keyChanges) ?? []
        tempoEvents = try data.decodeIfPresent([MIDITempoPoint].self, forKey: .tempoEvents) ?? []
        guard (1...1024).contains(bars), (meter.changes.last?.tick ?? 0) < meter.tick(atBar: bars),
              MIDITempoPoint.valid(tempoEvents, bpm: bpm, limit: meter.tick(atBar: bars)),
              SongSection.valid(sections, bars: bars),
              MIDIMarker.valid(markers, limit: meter.tick(atBar: bars)),
              KeyChange.valid(keyChanges, limit: meter.tick(atBar: bars)) else {
            throw MIDIProject.Failure.invalid
        }
        tempoMap = MIDITempoMap(bpm: bpm, events: tempoEvents)
        if let saved = try data.decodeIfPresent([MIDITrack].self, forKey: .tracks), !saved.isEmpty {
            tracks = saved
            active = min(saved.count - 1, max(0, try data.decodeIfPresent(Int.self, forKey: .active) ?? 0))
        } else {
            tracks = [MIDITrack(notes: try data.decode([MIDINote].self, forKey: .notes),
                                regionBars: try data.decodeIfPresent(Int.self, forKey: .regionBars))]
        }
        for index in tracks.indices { tracks[index].meter = meter }
    }

    // Changing the time grid must not move events or shorten an existing region.
    @discardableResult
    mutating func changeMeter(_ value: MIDIMeter) -> Bool {
        guard value != meter else { return true }
        var next = self
        next.meter = value
        next.tracks = tracks.map { $0.onGrid(value) }
        next.bars = max(bars, next.requiredBars(at: bpm))
        guard next.bars <= 1024 else { return false }
        self = next
        return true
    }

    @discardableResult
    mutating func setSignature(_ value: MIDIMeter?, at tick: Int) -> Bool {
        guard (0..<endTick).contains(tick), let grid = meter.setting(value, at: tick) else { return false }
        return changeMeter(grid)
    }

    @discardableResult
    mutating func moveSignature(from source: Int, to tick: Int) -> Bool {
        guard (1..<endTick).contains(tick), let moved = meter.moving(from: source, to: tick) else { return false }
        return changeMeter(moved)
    }

    @discardableResult
    mutating func moveKey(from source: Int, to tick: Int) -> Bool {
        guard (0..<endTick).contains(tick), let key = keyChanges.first(where: { $0.tick == source })?.key,
              !keyChanges.contains(where: { $0.tick == tick }) else { return false }
        setKey(nil, at: source)
        setKey(key, at: tick)
        return true
    }

    mutating func appendMIDI(_ imported: MIDIComposition) throws {
        let count = meter.bars(covering: imported.endTick)
        guard count <= 1024 else { throw ImportError.tooLong }
        guard tracks.count + imported.tracks.count < 65535 else { throw ImportError.tooManyTracks }
        let parts = imported.tracks.map { $0.onGrid(meter) }
        bars = max(bars, count)
        tracks += parts
    }

    var current: MIDITrack {
        get { tracks[active] }
        set { tracks[active] = newValue }
    }
    var notes: [MIDINote] {
        get { current.notes }
        set { current.notes = newValue }
    }
    var resolvedRegionBars: Int { min(bars, current.length) }
    var audibleTracks: [MIDITrack] {
        let soloing = self.soloing
        return tracks.filter { !$0.muted && (!soloing || $0.solo) && $0.hasPlayingNotes }
    }
    mutating func resizeRegion(to requestedBars: Int) {
        if let first = current.regions.first {
            current.resizeRegion(first.id, bars: requestedBars, limit: bars)
        }
    }

    var duration: TimeInterval {
        tempoMap.seconds(at: Double(endTick))
    }

    func excerpt(in ticks: Range<Int>, including ids: Set<UUID>? = nil) -> MIDIComposition? {
        let start = max(0, ticks.lowerBound)
        let end = min(endTick, ticks.upperBound)
        guard start < end else { return nil }

        return excerpt(in: start..<end, tracks: [current], including: ids)
    }

    func markerExcerpt(at tick: Int) -> MIDIComposition? {
        guard let range = markerRange(at: tick) else { return nil }
        return excerpt(in: range, tracks: tracks, including: nil)
    }

    private func excerpt(in range: Range<Int>, tracks: [MIDITrack], including ids: Set<UUID>?) -> MIDIComposition? {
        let grid = meter.excerpt(in: range)
        var parts = [MIDITrack]()
        for source in tracks {
            let notes = source.clipped(to: range, including: ids)
            guard !notes.isEmpty || (ids == nil && source.playbackControls.contains {
                range.contains($0.tick)
            }) else { continue }
            var part = MIDITrack(notes: notes)
            part.name = source.name
            part.program = source.program
            part.drums = source.drums
            part.variation = source.variation
            part.customPatch = source.customPatch
            part.sourceChannel = source.sourceChannel
            part.controls = source.clippedControls(to: range)
            parts.append(part)
        }
        guard !parts.isEmpty else { return nil }
        var result = MIDIComposition(bpm: bpm, bars: grid.bars(covering: range.count), meter: grid)
        result.copyTempo(from: self, in: range)
        result.keyChanges = keys(in: range)
        result.markers = markers(in: range)
        result.tracks = parts
        return result
    }

    func midiData(endTick: Int? = nil) -> Data {
        let parts = tracks.filter(\.hasExportableMIDI)
        let output = parts.isEmpty ? [current] : parts
        var data = Data("MThd".utf8)
        data.append(bigEndian: 6, bytes: 4)
        let end = endTick ?? self.endTick
        let changes = keyChanges.filter { $0.tick < end }
        let tempos = tempoMap.changes(in: 0..<max(0, end))
        let meters = meter.changes.prefix { $0.tick < end }
        var pendingMarkers = markers.prefix { $0.tick < end }
        let conductor = output.count > 1 || !tempos.isEmpty || !meters.isEmpty ||
            !pendingMarkers.isEmpty || changes.contains { $0.tick > 0 }
        data.append(bigEndian: conductor ? 1 : 0, bytes: 2)
        data.append(bigEndian: conductor ? output.count + 1 : 1, bytes: 2)
        data.append(bigEndian: Self.ticksPerBeat, bytes: 2)
        var metadata = Data()
        var last = 0
        func appendTempo(at tick: Int, microseconds: Int) {
            metadata.append(variableLength: tick - last)
            metadata.append(contentsOf: [0xFF, 0x51, 3])
            metadata.append(bigEndian: microseconds, bytes: 3)
            last = tick
        }
        func appendMeter(at tick: Int, signature: MIDIMeter) {
            metadata.append(variableLength: tick - last)
            metadata.append(contentsOf: [0xFF, 0x58, 4, UInt8(signature.numerator),
                                         UInt8(signature.denominator.trailingZeroBitCount),
                                         UInt8(96 / signature.denominator), 8])
            last = tick
        }
        appendTempo(at: 0, microseconds: tempoMap.microseconds(at: 0))
        appendMeter(at: 0, signature: meter)
        // Merge ordered event streams on one delta clock, with tempo first at ties.
        var pendingTempos = tempos[...]
        var pendingMeters = meters[...]
        var pendingKeys = changes[...]
        while !pendingTempos.isEmpty || !pendingMeters.isEmpty || !pendingKeys.isEmpty || !pendingMarkers.isEmpty {
            let tick = min(pendingTempos.first?.tick ?? Int.max, pendingMeters.first?.tick ?? Int.max,
                           pendingKeys.first?.tick ?? Int.max, pendingMarkers.first?.tick ?? Int.max)
            if pendingTempos.first?.tick == tick {
                appendTempo(at: tick, microseconds: pendingTempos.removeFirst().microseconds)
            }
            if pendingMeters.first?.tick == tick {
                appendMeter(at: tick, signature: pendingMeters.removeFirst().meter)
            }
            if pendingKeys.first?.tick == tick {
                let key = pendingKeys.removeFirst().key
                metadata.append(variableLength: tick - last)
                metadata.append(contentsOf: [0xFF, 0x59, 2, UInt8(truncatingIfNeeded: key.fifths), key.minor ? 1 : 0])
                last = tick
            }
            if pendingMarkers.first?.tick == tick {
                let name = pendingMarkers.removeFirst().name.utf8
                metadata.append(variableLength: tick - last)
                metadata.append(contentsOf: [0xFF, 0x06])
                metadata.append(variableLength: name.count)
                metadata.append(contentsOf: name)
                last = tick
            }
        }
        if conductor { data.appendTrack(metadata + Data([0, 255, 47, 0])) }
        // Reserve imported channels before assigning new and duplicated instrument tracks.
        let melodic = (UInt8(0)...15).filter { $0 != 9 }
        let reserved = Set(output.filter { !$0.drums }.compactMap(\.sourceChannel))
        var used = Set<UInt8>()
        var fallback = 0
        for part in output {
            let channel: UInt8
            if part.drums {
                channel = 9
            } else if let preferred = part.sourceChannel, melodic.contains(preferred), !used.contains(preferred) {
                channel = preferred
            } else if let available = melodic.first(where: { !used.contains($0) && !reserved.contains($0) }) {
                channel = available
            } else {
                channel = melodic.first(where: { !used.contains($0) }) ?? melodic[fallback % melodic.count]
                fallback += 1
            }
            used.insert(channel)
            let body = Self.trackData(part, channel: channel, end: end)
            data.appendTrack(conductor ? body : metadata + body)
        }
        return data
    }

    private static func trackData(_ part: MIDITrack, channel: UInt8, end: Int) -> Data {
        struct Event {
            let tick: Int
            let order: Int
            let bytes: [UInt8]
        }

        var events = [Event(tick: 0, order: 0, bytes: [0xC0 | channel, part.program])]
        if let bank = part.variation {
            events.append(Event(tick: 0, order: -1, bytes: [0xB0 | channel, 0, bank]))
        }
        // End the old voice, restore controller state, then attack the new note.
        for point in part.playbackControls where point.tick >= 0 && point.tick <= end {
            guard point.kind.range.contains(point.value) else { continue }
            switch point.kind {
            case .bend:
                let value = point.value + 8192
                events.append(Event(tick: point.tick, order: 2,
                                    bytes: [0xE0 | channel, UInt8(value & 127), UInt8(value >> 7)]))
            default:
                events.append(Event(tick: point.tick, order: 3,
                                    bytes: [0xB0 | channel, UInt8(point.kind.rawValue), UInt8(point.value)]))
            }
        }
        for note in part.playbackNotes {
            events.append(Event(tick: note.startTick, order: 4,
                                bytes: [0x90 | channel, UInt8(note.pitch), UInt8(note.velocity)]))
            events.append(Event(tick: note.startTick + note.durationTicks, order: 1,
                                bytes: [0x80 | channel, UInt8(note.pitch), 0]))
        }
        events.sort { ($0.tick, $0.order) < ($1.tick, $1.order) }

        var track = Data()
        if let name = part.name {
            track.append(contentsOf: [0, 0xFF, 0x03])
            track.append(variableLength: name.utf8.count)
            track.append(contentsOf: name.utf8)
        }
        var previousTick = 0
        for event in events {
            track.append(variableLength: event.tick - previousTick)
            track.append(contentsOf: event.bytes)
            previousTick = event.tick
        }
        track.append(variableLength: max(0, end - previousTick))
        track.append(contentsOf: [0xFF, 0x2F, 0])

        return track
    }
}

private extension Data {
    // AVMIDIMetaEvent exposes the type but not the text. Read only the leading
    // metadata, leaving all voice events and timing to AVAudioSequencer.
    func trackTitles(count: Int) -> [Int: String] {
        var bytes = self[...]
        func number(_ length: Int) -> Int? {
            guard bytes.count >= length else { return nil }
            defer { bytes = bytes.dropFirst(length) }
            return bytes.prefix(length).reduce(0) { ($0 << 8) | Int($1) }
        }
        guard number(4) == 0x4D546864, let header = number(4), header >= 6,
              let format = number(2), let total = number(2), total == count || (format == 1 && total == count + 1)
        else { return [:] }
        bytes = bytes.dropFirst(header - 4)
        var titles: [Int: String] = [:]
        for index in 0..<total {
            guard number(4) == 0x4D54726B, let size = number(4), size <= bytes.count else { return [:] }
            let target = index - (total - count)
            if target >= 0 { titles[target] = bytes.prefix(size).initialTrackTitle() }
            bytes = bytes.dropFirst(size)
        }
        return titles
    }

    func initialTrackTitle() -> String? {
        var events = self[...]
        while events.starts(with: [0, 0xFF]), events.count >= 4 {
            let type = events[events.startIndex + 2]
            events = events.dropFirst(3)
            var length = 0
            for index in 0..<4 {
                guard let byte = events.popFirst() else { return nil }
                length = (length << 7) | Int(byte & 127)
                if byte < 128 { break }
                if index == 3 { return nil }
            }
            guard length <= events.count else { return nil }
            if type == 3 {
                guard length <= 4096 else { return nil }
                return String(data: events.prefix(length), encoding: .utf8)
            }
            events = events.dropFirst(length)
        }
        return nil
    }

    mutating func appendTrack(_ track: Data) {
        append(contentsOf: "MTrk".utf8)
        append(bigEndian: track.count, bytes: 4)
        append(track)
    }

    mutating func append(bigEndian value: Int, bytes: Int) {
        for shift in (0..<bytes).reversed() {
            append(UInt8((value >> (shift * 8)) & 0xFF))
        }
    }

    mutating func append(variableLength value: Int) {
        var remaining = value
        var bytes = [UInt8(remaining & 0x7F)]
        remaining >>= 7
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0x7F) | 0x80, at: 0)
            remaining >>= 7
        }
        append(contentsOf: bytes)
    }
}

enum MIDIComposerError: LocalizedError {
    case soundBankMissing
    case renderingFailed
    case invalidBounceRange
    case bounceTooLarge

    var errorDescription: String? {
        switch self {
        case .soundBankMissing: "The macOS instrument sound bank is unavailable."
        case .renderingFailed: "The audio engine could not render the MIDI composition."
        case .invalidBounceRange: "Choose a nonempty range inside the project."
        case .bounceTooLarge: "This export exceeds the 4 GiB WAV size limit. Choose a shorter range."
        }
    }
}

extension MIDIMeter {
    // Keep the playhead's fractional position in the beat when the count-in
    // crosses a change of beat unit or a shortened bar.
    func leadStart(before tick: Int, beats: Int) -> Int {
        guard beats > 0 else { return tick }
        let beat = self.beat(at: tick)
        let start = self.tick(atBeat: beat)
        let target = self.tick(atBeat: beat - beats)
        guard tick != start else { return target }
        let length = self.tick(atBeat: beat + 1) - start
        let earlier = self.tick(atBeat: beat - beats + 1) - target
        return target + (tick - start) * earlier / length
    }
}

/// Map project ticks to the sequencer's local beat zero, including count-in and cycle boundaries.
struct PlaybackWindow {
    let range: Range<Int>
    let padding: Int
    let looping: Bool
    private let map: MIDITempoMap?
    private let referenceBPM: Double
    private let originSeconds: Double

    init(end: Int, start: Int, cycle: Range<Int>?, leadInBeats: Int, meter: MIDIMeter = .common,
         song: MIDIComposition? = nil) {
        let origin = meter.leadStart(before: start, beats: leadInBeats)
        range = cycle ?? max(0, origin)..<end
        padding = cycle == nil ? max(0, -origin) : 0
        looping = cycle != nil
        map = song.flatMap { $0.tempoEvents.isEmpty ? nil : $0.tempoMap }
        referenceBPM = Double(song?.bpm ?? 120)
        originSeconds = map?.seconds(at: Double(range.lowerBound - padding)) ?? 0
    }

    private var ppq: Double { Double(MIDIComposition.ticksPerBeat) }
    // AVMusicTrack loops its own beat range independently of the tempo track.
    // Use one constant sequencer clock and project all tracks onto it, even for partial loops.
    var length: Double { beat(at: range.upperBound) }

    func beat(at tick: Int) -> Double {
        guard let map else { return Double(tick - range.lowerBound + padding) / ppq }
        return (map.seconds(at: Double(tick)) - originSeconds) * referenceBPM / 60
    }

    func tick(atBeat beat: Double) -> Double {
        guard let map else { return beat * ppq + Double(range.lowerBound - padding) }
        return map.tick(at: originSeconds + beat * 60 / referenceBPM)
    }

    func performanceTick(atBeat beat: Double) -> Int {
        guard looping else { return Int(tick(atBeat: beat).rounded()) }
        let loops = Int(beat / length)
        let phase = beat - Double(loops) * length
        return loops * range.count + Int(tick(atBeat: phase).rounded())
    }

    private func add(_ note: MIDINote, to track: AVMusicTrack) {
        let tick = range.lowerBound + note.startTick
        let start = beat(at: tick)
        let duration = map == nil ? Double(note.durationTicks) / ppq : beat(at: tick + note.durationTicks) - start
        let event = AVMIDINoteEvent(channel: 0, key: UInt32(note.pitch), velocity: UInt32(note.velocity),
                                    duration: duration)
        track.addEvent(event, at: start)
    }

    // Chase values from before the window. A looping sequence must also
    // restore neutral controllers if a change first occurs mid-cycle.
    private func controls(_ part: MIDITrack) -> [MIDIControlPoint] {
        var points = part.clippedControls(to: range)
        guard looping else { return points }
        for kind in MIDIControlPoint.Kind.allCases {
            if let first = points.first(where: { $0.kind == kind }), first.tick > 0 {
                points.insert(MIDIControlPoint(tick: 0, kind: kind, value: kind.neutral), at: 0)
            }
        }
        return points
    }

    private func add(_ point: MIDIControlPoint, to track: AVMusicTrack) {
        guard point.kind.range.contains(point.value) else { return }
        let beat = beat(at: range.lowerBound + point.tick)
        // Channel 1 carries held notes started by a live edit.
        for channel: UInt32 in [0, 1] {
            switch point.kind {
            case .bend:
                let event = AVMIDIPitchBendEvent(channel: channel, value: UInt32(point.value + 8192))
                track.addEvent(event, at: beat)
            default:
                guard let type = AVMIDIControlChangeEvent.MessageType(rawValue: point.kind.rawValue) else { return }
                let event = AVMIDIControlChangeEvent(channel: channel, messageType: type, value: UInt32(point.value))
                track.addEvent(event, at: beat)
            }
        }
    }

    func write(_ part: MIDITrack, to track: AVMusicTrack) {
        for point in controls(part) { add(point, to: track) }
        for note in part.clipped(to: range) { add(note, to: track) }
        track.lengthInBeats = length
        if looping {
            track.loopRange = AVMakeBeatRange(0, length)
            track.numberOfLoops = AVMusicTrackLoopCount.forever.rawValue
            track.isLoopingEnabled = true
        }
    }

    // Compare sounding values, since regenerating accompaniment and expanding loops assign new IDs.
    func replace(_ before: MIDITrack, with after: MIDITrack, on track: AVMusicTrack,
                 previousWindow: PlaybackWindow? = nil) {
        let prior = previousWindow ?? self
        // Avoid expanding every looped note during a controller-only drag.
        let timelineChanged = prior.range != range || !before.hasSamePlaybackLayout(as: after)
        let notesChanged = timelineChanged || before.notes != after.notes
        let controlsChanged = timelineChanged || before.controls != after.controls
        let old = Dictionary(grouping: notesChanged ? before.clipped(to: prior.range) : [], by: \.startTick)
        let new = Dictionary(grouping: notesChanged ? after.clipped(to: range) : [], by: \.startTick)
        let changed = Set(old.keys).union(new.keys).filter { tick in
            guard let a = old[tick], let b = new[tick] else { return true }
            return !a.elementsEqual(b) { $0.pitch == $1.pitch && $0.durationTicks == $1.durationTicks && $0.velocity == $1.velocity }
        }
        let oldControls = Dictionary(grouping: controlsChanged ? prior.controls(before) : [], by: \.tick)
        let newControls = Dictionary(grouping: controlsChanged ? controls(after) : [], by: \.tick)
        let edited = Set(oldControls.keys).union(newControls.keys).filter { oldControls[$0] != newControls[$0] }
        let affected = changed.union(edited)
        if let first = affected.min(), let last = affected.max() {
            let lower = max(0, beat(at: range.lowerBound + first) - 0.000001)
            let span = AVMakeBeatRange(lower, beat(at: range.lowerBound + last + 1) - lower)
            // Clearing an empty music track raises an exception. Never remove
            // unrelated note-ons when editing a controller at the same tick.
            track.enumerateEvents(in: span) { event, beat, remove in
                let tick = Int(tick(atBeat: beat.pointee).rounded()) - range.lowerBound
                if event is AVMIDINoteEvent {
                    if changed.contains(tick) { remove.pointee = true }
                } else if edited.contains(tick), event is AVMIDIPitchBendEvent || event is AVMIDIControlChangeEvent {
                    remove.pointee = true
                }
            }
            for tick in edited.sorted() {
                for point in newControls[tick] ?? [] { add(point, to: track) }
            }
            for tick in changed.sorted() {
                for note in new[tick] ?? [] { add(note, to: track) }
            }
        }
        if prior.length != length { track.lengthInBeats = length }
    }

    func expression(_ part: MIDITrack, at tick: Int) -> MIDIExpression {
        // Rounding a playhead immediately before a wrap can yield the exclusive end.
        let at = looping && tick == range.upperBound ? range.lowerBound : max(range.lowerBound, min(tick, range.upperBound - 1))
        var value = MIDIExpression()
        for point in part.clippedControls(to: at..<(at + 1)) {
            value[point.kind] = point.value
        }
        return value
    }

    func retriggeredPitches(_ part: MIDITrack) -> Set<Int> {
        guard looping else { return [] }
        return Set(part.clipped(to: range.prefix(1)).map(\.pitch))
    }

    func held(_ part: MIDITrack, at tick: Int) -> [Int: MIDINote] {
        var sounding = [Int: MIDINote]()
        guard range.contains(tick) else { return sounding }
        for note in part.playbackNotes where note.startTick < tick && tick < note.startTick + note.durationTicks {
            if let previous = sounding[note.pitch], previous.startTick > note.startTick { continue }
            sounding[note.pitch] = note
        }
        return sounding
    }
}

@MainActor
final class MIDITransport: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var position: TimeInterval = 0

    private var engine: AVAudioEngine?
    private var sequencer: AVAudioSequencer?
    private var duration: TimeInterval = 0
    private var instruments: [UUID: AVAudioUnitSampler] = [:]
    private var players: [StemPlayer] = []
    private var window: PlaybackWindow?
    private var musicTracks: [UUID: AVMusicTrack] = [:]
    private var addedSequences: [UUID: AVAudioSequencer] = [:]
    private var releases = [UUID: [Int: Task<Void, Never>]]()
    private(set) var levels = MixerLevels()

    func synchronize(from old: MIDIComposition, to song: MIDIComposition) throws {
        let retime = old.bpm != song.bpm || old.tempoEvents != song.tempoEvents
        let resize = old.endTick != song.endTick
        guard isPlaying else {
            if retime || resize { seek(to: tick(bpm: old.bpm), in: song) }
            return
        }
        guard var window, let sequencer, let engine else { return }
        if retime && (!old.tempoEvents.isEmpty || !song.tempoEvents.isEmpty) {
            let beat = max(0, sequencer.currentPositionInBeats)
            let elapsed = window.performanceTick(atBeat: beat) + completedCycleTicks
            let cursor = window.looping ? window.range.lowerBound + (elapsed - window.range.lowerBound) % window.range.count : elapsed
            let cycle = window.looping ? window.range : nil
            let clicks = clickTrack?.isMuted == false
            let lead = cursor < startTick && !window.looping ? countInBeats : 0
            let start = lead > 0 ? startTick : cursor
            seek(to: start, in: song)
            guard start < song.endTick, (cycle?.upperBound ?? 0) <= song.endTick else { return }
            try play(song, cycle: cycle, metronome: clicks, countIn: lead, resumeAt: cursor)
            completedCycleTicks = elapsed - cursor
            return
        }
        let previousWindow = window
        let end = song.endTick
        if resize {
            let current = tick(bpm: old.bpm)
            guard current < end, startTick < end, !window.looping || window.range.upperBound <= end else {
                seek(to: current, in: song)
                return
            }
            if !window.looping {
                if let clickTrack, old.meter == song.meter, end > clickEnd {
                    Self.writeClicks(clickTrack, from: clickEnd, to: end,
                                     window: window, meter: song.meter)
                    clickEnd = end
                }
                window = PlaybackWindow(end: end, start: startTick, cycle: nil, leadInBeats: countInBeats, meter: countInMeter, song: song)
                self.window = window
            }
        }
        if old.meter != song.meter, let clickTrack {
            let origin = window.range.lowerBound - window.padding
            clickTrack.enumerateEvents(in: AVMakeBeatRange(0, .greatestFiniteMagnitude)) { _, _, remove in
                remove.pointee = true
            }
            if origin < startTick {
                Self.writeClicks(clickTrack, from: origin, to: startTick, window: window, meter: countInMeter)
            }
            Self.writeClicks(clickTrack, from: startTick, to: window.range.upperBound, window: window, meter: song.meter)
            clickTrack.lengthInBeats = window.length
            clickEnd = end
        }
        if retime || resize {
            // The sequencer stays on its original beat grid. Its rate changes wall-clock speed.
            if retime {
                sequencer.rate = Float(song.bpm) / Float(initialTempo)
                for sequence in addedSequences.values { sequence.rate = sequencer.rate }
            }
            setClock(song)
            position = playTime
            if retime {
                for part in song.tracks {
                    guard let sampler = instruments[part.id], let tasks = releases[part.id] else { continue }
                    let now = tick(bpm: song.bpm)
                    let held = window.held(part, at: now)
                    let retriggers = window.retriggeredPitches(part)
                    for (pitch, task) in tasks {
                        task.cancel()
                        if let note = held[pitch] {
                            scheduleRelease(note, id: part.id, sampler: sampler, now: now, window: window,
                                            bpm: song.bpm, retriggers: retriggers)
                        } else {
                            sampler.stopNote(UInt8(pitch), onChannel: 1)
                            releases[part.id]?[pitch] = nil
                        }
                    }
                }
            }
        }
        let previous = Dictionary(uniqueKeysWithValues: old.tracks.map { ($0.id, $0) })
        do {
            let stems = Dictionary(uniqueKeysWithValues: old.stems.map { ($0.id, $0) })
            let removed = Set(stems.keys).subtracting(song.stems.map(\.id))
            let affected = removed.union(song.stems.compactMap { stem in
                retime || stems[stem.id]?.matchesTimeline(stem) != true ? stem.id : nil
            })
            if !affected.isEmpty {
                try refreshAudio(affected, song: song, window: window, sequencer: sequencer, engine: engine)
                for id in removed { levels.remove(id, from: engine) }
            }
            for id in Set(musicTracks.keys).subtracting(song.tracks.map(\.id)) {
                removeInstrument(id, from: engine, clock: sequencer)
            }
            for after in song.tracks {
                guard let before = previous[after.id], let sampler = instruments[after.id],
                      let track = musicTracks[after.id] else {
                    try join(after, in: song, window: window, engine: engine, clock: sequencer)
                    continue
                }
                let voiceChanged = before.program != after.program || before.drums != after.drums || before.variation != after.variation
                    || before.customPatch != after.customPatch
                if voiceChanged {
                    // A running sampler can drop attacks issued immediately after
                    // a bank reload. Prepare a new destination on the same strip.
                    try join(after, in: song, window: window, engine: engine, clock: sequencer)
                    continue
                }
                let timelineChanged = previousWindow.range != window.range || !before.hasSamePlaybackLayout(as: after)
                let notesChanged = timelineChanged || before.notes != after.notes
                let controlsChanged = timelineChanged || before.controls != after.controls
                if notesChanged || controlsChanged {
                    window.replace(before, with: after, on: track, previousWindow: previousWindow)
                }
                if controlsChanged {
                    chaseControls(after, sampler: sampler, window: window, bpm: song.bpm, previous: before)
                }
                if notesChanged {
                    chase(before, after, sampler: sampler, window: window, bpm: song.bpm)
                }
            }
        } catch {
            pause()
            throw error
        }
        levels.apply(song)
        engine.mainMixerNode.outputVolume = song.outputVolume
        Self.mix(song, instruments: instruments)
        StemPlayer.mix(players, song: song)
    }

    // Destinations are fixed while a sequence plays. Bind new parts before starting
    // their sequence on the same engine and use the original sequence as the clock.
    private func join(_ part: MIDITrack, in song: MIDIComposition, window: PlaybackWindow,
                      engine: AVAudioEngine, clock: AVAudioSequencer) throws {
        let sampler = try attachInstrument(part, to: engine, levels: levels)
        sampler.volume = part.muted || (song.soloing && !part.solo) ? 0 : part.volume
        sampler.pan = part.pan
        let sequence = AVAudioSequencer(audioEngine: engine)
        sequence.tempoTrack.addEvent(AVExtendedTempoEvent(tempo: Double(initialTempo)), at: 0)
        let track = sequence.createAndAppendTrack()
        track.destinationAudioUnit = sampler
        window.write(part, to: track)
        sequence.rate = clock.rate
        if instruments[part.id] != nil {
            removeInstrument(part.id, from: engine, clock: clock, keepStrip: true)
        }
        // Detaching the previous sampler reconfigures the running engine.
        // Prepare the sequence against the final graph before chasing notes.
        sequence.prepareToPlay()
        let beat = max(0, clock.currentPositionInBeats)
        sequence.currentPositionInBeats = window.looping
            ? beat.truncatingRemainder(dividingBy: track.loopRange.length) : beat
        try sequence.start()
        addedSequences[part.id] = sequence
        instruments[part.id] = sampler
        musicTracks[part.id] = track
        chaseControls(part, sampler: sampler, window: window, bpm: song.bpm)
        chase(MIDITrack(), part, sampler: sampler, window: window, bpm: song.bpm)
    }

    private func removeInstrument(_ id: UUID, from engine: AVAudioEngine, clock: AVAudioSequencer,
                                  keepStrip: Bool = false) {
        if let tasks = releases.removeValue(forKey: id) {
            for task in tasks.values { task.cancel() }
        }
        if let track = musicTracks.removeValue(forKey: id) {
            track.isMuted = true
            if let sequence = addedSequences.removeValue(forKey: id) { sequence.stop() }
            else { _ = clock.removeTrack(track) }
        }
        if let sampler = instruments.removeValue(forKey: id) {
            sampler.volume = 0
            for channel: UInt8 in [0, 1] {
                sampler.sendController(120, withValue: 0, onChannel: channel)
            }
            engine.detach(sampler)
        }
        if !keepStrip { levels.remove(id, from: engine) }
    }

    private func refreshAudio(_ ids: Set<UUID>, song: MIDIComposition, window: PlaybackWindow,
                              sequencer: AVAudioSequencer, engine: AVAudioEngine) throws {
        let origin = window.range.lowerBound - window.padding
        let cycle = window.looping ? window.range : nil
        let beat = max(0, sequencer.currentPositionInBeats)
        let phase = window.looping ? beat.truncatingRemainder(dividingBy: window.length) : beat
        let elapsed = max(0, window.tick(atBeat: phase) - Double(origin))
        var selected = song
        selected.stems.removeAll { !ids.contains($0.id) }
        let next = try StemPlayer.attach(to: engine, song: selected, origin: origin, cycle: cycle,
                                         levels: levels, elapsedTicks: elapsed)
        for player in players where ids.contains(player.id) {
            player.node.stop()
            player.detach(from: engine)
        }
        players.removeAll { ids.contains($0.id) }
        players.append(contentsOf: next)
        StemPlayer.mix(next, song: song)
        let at = AVAudioTime(hostTime: mach_absolute_time())
        for player in next { player.node.play(at: at) }
    }

    private func chaseControls(_ part: MIDITrack, sampler: AVAudioUnitSampler, window: PlaybackWindow,
                               bpm: Int, previous: MIDITrack? = nil) {
        let value = window.expression(part, at: tick(bpm: bpm))
        // Reset removed lanes, but leave a patch's untouched controller defaults alone.
        var lanes = Set(part.controls.map(\.kind))
        if let previous { lanes.formUnion(previous.controls.map(\.kind)) }
        for channel: UInt8 in [0, 1] {
            sampler.sendPitchBend(value.pitchBendValue, onChannel: channel)
            for kind in lanes where kind != .bend {
                sampler.sendController(UInt8(kind.rawValue), withValue: UInt8(value[kind]), onChannel: channel)
            }
        }
    }

    /// Start newly held notes on a separate channel so the previous sequence's pending
    /// note-offs cannot silence them. Velocity-only edits take effect on the next attack.
    private func chase(_ before: MIDITrack, _ after: MIDITrack, sampler: AVAudioUnitSampler,
                       window: PlaybackWindow, bpm: Int) {
        let now = tick(bpm: bpm)
        let old = window.held(before, at: now)
        let new = window.held(after, at: now)
        let retriggers = new.isEmpty ? [] : window.retriggeredPitches(after)
        for pitch in Set(old.keys).union(new.keys) {
            if let a = old[pitch], let b = new[pitch], a.startTick == b.startTick && a.durationTicks == b.durationTicks {
                continue
            }
            let key = UInt8(pitch)
            if old[pitch] != nil { sampler.stopNote(key, onChannel: 0) }
            if let release = releases[after.id]?.removeValue(forKey: pitch) {
                release.cancel()
                sampler.stopNote(key, onChannel: 1)
            }
            guard let note = new[pitch] else { continue }
            sampler.startNote(key, withVelocity: UInt8(note.velocity), onChannel: 1)
            scheduleRelease(note, id: after.id, sampler: sampler, now: now, window: window,
                            bpm: bpm, retriggers: retriggers)
        }
    }

    private func scheduleRelease(_ note: MIDINote, id: UUID, sampler: AVAudioUnitSampler,
                                 now: Int, window: PlaybackWindow, bpm: Int, retriggers: Set<Int>) {
        let end = min(window.range.upperBound, note.startTick + note.durationTicks)
        var seconds = (window.beat(at: end) - window.beat(at: now)) * 60 / Double(bpm)
        // The sampler can release a same-key attack across channels. Give the
        // live note-off a render buffer of headroom before the cycle restarts.
        if end == window.range.upperBound && retriggers.contains(note.pitch) {
            seconds = max(0, seconds - 0.030)
        }
        let pitch = note.pitch
        releases[id, default: [:]][pitch] = Task { [weak self, weak sampler] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            sampler?.stopNote(UInt8(pitch), onChannel: 1)
            self?.releases[id]?[pitch] = nil
        }
    }

    nonisolated private static func mix(_ song: MIDIComposition, instruments: [UUID: AVAudioUnitSampler]) {
        let audible = Set(song.audibleTracks.map(\.id))
        for part in song.tracks {
            instruments[part.id]?.volume = audible.contains(part.id) ? part.volume : 0
            instruments[part.id]?.pan = part.pan
        }
    }

    private var startOffset: TimeInterval = 0
    private var loopDuration: TimeInterval?
    private var clickTrack: AVMusicTrack?
    private var clickEnd = 0
    private var countInBeats = 0
    private var countInMeter = MIDIMeter.common
    private var leadTime: TimeInterval = 0
    private var initialTempo = 120
    private var startTick = 0
    private var completedCycleTicks = 0
    private var tempoMap: MIDITempoMap?
    private var secondsPerBeat = 0.5
    private var clock: TimeInterval { (sequencer?.currentPositionInBeats ?? 0) * secondsPerBeat }

    private func setClock(_ song: MIDIComposition) {
        secondsPerBeat = 60 / Double(song.bpm)
        let map = song.tempoMap
        tempoMap = song.tempoEvents.isEmpty ? nil : map
        startOffset = map.seconds(at: Double(startTick))
        leadTime = startOffset - map.seconds(at: Double(countInMeter.leadStart(before: startTick, beats: countInBeats)))
        duration = map.seconds(at: Double(song.endTick))
        if let window, window.looping {
            loopDuration = map.seconds(at: Double(window.range.upperBound)) - startOffset
        }
    }

    var remainingBeats: Int {
        guard isPlaying, countInBeats > 0, let sequencer, let window else { return 0 }
        let tick = window.tick(atBeat: max(0, sequencer.currentPositionInBeats))
        guard tick < Double(startTick) else { return 0 }
        for beats in 1...countInBeats where tick >= Double(countInMeter.leadStart(before: startTick, beats: beats)) {
            return beats
        }
        return countInBeats
    }

    func setMetronome(_ enabled: Bool) {
        clickTrack?.isMuted = !enabled
    }

    func performanceTick(bpm: Int) -> Int? {
        guard let tick = captureTick(bpm: bpm) else { return nil }
        guard let window, window.looping, let sequencer else { return tick }
        return completedCycleTicks + window.performanceTick(atBeat: max(0, sequencer.currentPositionInBeats))
    }

    func captureTick(bpm: Int) -> Int? {
        guard isPlaying, remainingBeats == 0 else { return nil }
        return tick(bpm: bpm)
    }

    private var playTime: TimeInterval {
        guard isPlaying else { return position }
        let elapsed = max(0, clock)
        if let loopDuration {
            return startOffset + elapsed.truncatingRemainder(dividingBy: loopDuration)
        }
        return max(0, min(duration, startOffset + elapsed - leadTime))
    }

    func pause() {
        let pausedAt = remainingBeats > 0 ? startOffset : playTime
        stop()
        position = pausedAt
    }

    func seek(to tick: Int, in song: MIDIComposition) {
        stop()
        let clamped = max(0, min(tick, song.endTick - 1))
        tempoMap = song.tempoEvents.isEmpty ? nil : song.tempoMap
        position = song.tempoMap.seconds(at: Double(clamped))
    }

    func tick(bpm: Int) -> Int {
        if let window, window.looping, let sequencer {
            let tick = window.performanceTick(atBeat: max(0, sequencer.currentPositionInBeats))
            return window.range.lowerBound + (tick - window.range.lowerBound) % window.range.count
        }
        if let tempoMap { return Int(tempoMap.tick(at: playTime).rounded()) }
        return Int((playTime * Double(bpm * MIDIComposition.ticksPerBeat) / 60).rounded())
    }

    func play(_ composition: MIDIComposition, cycle: Range<Int>? = nil,
              metronome: Bool = false, countIn: Int = 0, resumeAt: Int? = nil) throws {
        let end = composition.endTick
        let cursor = tick(bpm: composition.bpm)
        let start = cycle?.lowerBound ?? (cursor >= end ? 0 : cursor)
        stop()
        if let cycle, cycle.lowerBound < 0 || cycle.upperBound > end || cycle.isEmpty {
            throw MIDIComposerError.renderingFailed
        }
        initialTempo = composition.bpm
        startTick = start
        countInMeter = composition.meter
        countInBeats = cycle == nil ? max(0, min(countIn, 32)) : 0
        window = PlaybackWindow(end: end, start: start, cycle: cycle, leadInBeats: countInBeats, meter: composition.meter, song: composition)
        setClock(composition)
        position = max(0, startOffset - leadTime)
        let (engine, sequencer, instruments) = try Self.makeGraph(composition, cycle: cycle, start: start,
                                                                  leadInBeats: countInBeats, levels: levels,
                                                                  includeEmpty: true)
        musicTracks = Dictionary(uniqueKeysWithValues: zip(composition.tracks.map(\.id), sequencer.tracks))
        let origin = countInMeter.leadStart(before: start, beats: countInBeats)
        let offset = max(0, (resumeAt ?? origin) - origin)
        let players = try StemPlayer.attach(to: engine, song: composition,
                                            origin: origin,
                                            cycle: cycle, levels: levels, elapsedTicks: Double(offset))
        levels.apply(composition)
        try levels.checkInserts()
        levels.monitor(engine)
        clickEnd = end
        clickTrack = try Self.addClick(to: sequencer, engine: engine, range: cycle ?? start..<end,
                                       loop: cycle != nil, countIn: countInBeats, meter: composition.meter, song: composition)
        setMetronome(metronome)
        self.instruments = instruments
        try engine.start()
        sequencer.prepareToPlay()
        if offset > 0, let window { sequencer.currentPositionInBeats = window.beat(at: origin + offset) }
        try sequencer.start()
        if !players.isEmpty {
            // Beat-to-host conversion is unavailable until the sequencer's first render.
            // Give all players the same host timestamp at transport start.
            let startTime = AVAudioTime(hostTime: mach_absolute_time())
            for player in players { player.node.play(at: startTime) }
        }
        self.players = players
        self.engine = engine
        self.sequencer = sequencer
        isPlaying = true
        if offset > 0, let window {
            position = playTime
            for part in composition.tracks {
                guard let sampler = instruments[part.id] else { continue }
                chaseControls(part, sampler: sampler, window: window, bpm: composition.bpm)
                chase(MIDITrack(), part, sampler: sampler, window: window, bpm: composition.bpm)
            }
        }
    }

    func refillStems() {
        for player in players { player.refill() }
    }

    func update() {
        guard isPlaying else { return }
        levels.update()
        refillStems()
        position = playTime
        if loopDuration == nil && position >= duration { stop() }
    }

    func stop() {
        completedCycleTicks = 0
        loopDuration = nil
        countInBeats = 0
        leadTime = 0
        clickTrack = nil
        window = nil
        for tasks in releases.values { for task in tasks.values { task.cancel() } }
        releases.removeAll()
        for sequence in addedSequences.values { sequence.stop() }
        addedSequences.removeAll()
        musicTracks.removeAll()
        sequencer?.stop()
        for player in players { player.node.stop() }
        players.removeAll()
        levels.stopAnalysis()
        engine?.stop()
        sequencer = nil
        instruments.removeAll()
        engine = nil
        levels = MixerLevels()
        position = 0
        isPlaying = false
    }

    nonisolated private static func bounceFrames(_ composition: MIDIComposition, range: Range<Int>?,
                                                tail: Bool, floatingPoint: Bool) throws -> Range<Int64> {
        guard (1...1024).contains(composition.bars) else { throw MIDIComposerError.invalidBounceRange }
        let project = 0..<composition.endTick
        let ticks = range ?? project
        guard !ticks.isEmpty, ticks.lowerBound >= 0, ticks.upperBound <= project.upperBound else {
            throw MIDIComposerError.invalidBounceRange
        }
        // Round absolute endpoints so neighboring selections share an exact cut.
        let grid = AudioFrameGrid(rate: 44_100, tempoMap: composition.tempoMap)
        let start = grid.frame(at: ticks.lowerBound)
        let end = grid.frame(at: ticks.upperBound)
        guard start < end else { throw MIDIComposerError.invalidBounceRange }
        let stop = end + (tail && ticks == project ? 44_100 : 0)
        try validateWAVFrames(start..<stop, floatingPoint: floatingPoint)
        return start..<stop
    }

    nonisolated static func validateWAVFrames(_ frames: Range<Int64>, floatingPoint: Bool = false) throws {
        guard frames.lowerBound >= 0, !frames.isEmpty else { throw MIDIComposerError.invalidBounceRange }
        // Classic RIFF uses a 32-bit size. Reserve space for the format and metadata chunks.
        let bytesPerFrame: Int64 = floatingPoint ? 8 : 6
        guard frames.upperBound - frames.lowerBound <= (Int64(UInt32.max) - 4096) / bytesPerFrame else {
            throw MIDIComposerError.bounceTooLarge
        }
    }

    nonisolated static func bounceFrameCount(_ composition: MIDIComposition, range: Range<Int>?,
                                            tail: Bool, floatingPoint: Bool = false) throws -> Int64 {
        let frames = try bounceFrames(composition, range: range, tail: tail, floatingPoint: floatingPoint)
        return frames.upperBound - frames.lowerBound
    }

    nonisolated static func renderWAV(_ composition: MIDIComposition, to url: URL, range: Range<Int>? = nil,
                                     tail: Bool = true, floatingPoint: Bool = false) throws {
        let frames = try bounceFrames(composition, range: range, tail: tail, floatingPoint: floatingPoint)
        let pass = try OfflineBounce(composition, endTick: range?.upperBound ?? composition.endTick)
        defer { pass.stop() }
        try pass.write(to: url, frames: frames, floatingPoint: floatingPoint)
    }

    /// One forward-only engine clock for a single file or any ordered, disjoint set of cuts.
    struct OfflineBounce {
        private let engine: AVAudioEngine
        private let sequencer: AVAudioSequencer
        private let players: [StemPlayer]
        private let channels: MixerLevels

        init(_ composition: MIDIComposition, endTick: Int) throws {
            try Task.checkCancellation()
            guard (1...1024).contains(composition.bars), endTick > 0, endTick <= composition.endTick else {
                throw MIDIComposerError.invalidBounceRange
            }
            let channels = MixerLevels(offline: true)
            let (engine, sequencer, _) = try MIDITransport.makeGraph(composition, levels: channels)
            try Task.checkCancellation()
            // Keep solo flags intact, but do not resolve files that only play after the last cut.
            var sources = composition
            if endTick < composition.endTick {
                for index in sources.stems.indices {
                    try Task.checkCancellation()
                    sources.stems[index].regions.removeAll { $0.startTick >= endTick }
                }
            }
            let players = try StemPlayer.attach(to: engine, song: sources, levels: channels)
            try Task.checkCancellation()
            channels.apply(composition)
            try channels.checkInserts()
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
            try engine.start()
            self.engine = engine
            self.sequencer = sequencer
            self.players = players
            self.channels = channels
            do {
                sequencer.prepareToPlay()
                if !sequencer.tracks.isEmpty { try sequencer.start() }
                for player in players { player.node.play() }
                try Task.checkCancellation()
            } catch {
                stop()
                throw error
            }
        }

        func stop() {
            for player in players { player.node.stop() }
            sequencer.stop()
            engine.stop()
        }

        func write(to url: URL, frames: Range<Int64>, floatingPoint: Bool = false) throws {
            try Task.checkCancellation()
            try MIDITransport.validateWAVFrames(frames, floatingPoint: floatingPoint)
            guard engine.manualRenderingSampleTime <= frames.lowerBound else {
                throw MIDIComposerError.invalidBounceRange
            }
            // On macOS 14 AVAudioFile finalizes its WAV header on release.
            try autoreleasepool {
                let file = try AVAudioFile(forWriting: url, settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 44_100,
                    AVNumberOfChannelsKey: 2,
                    AVLinearPCMBitDepthKey: floatingPoint ? 32 : 24,
                    AVLinearPCMIsFloatKey: floatingPoint
                ])
                defer { if #available(macOS 15.0, *) { file.close() } }
                try MIDITransport.writeBounce(engine, to: file, frames: frames)
            }
        }
    }

    nonisolated private static func writeBounce(_ engine: AVAudioEngine, to file: AVAudioFile,
                                               frames: Range<Int64>) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)
        else { throw MIDIComposerError.renderingFailed }
        var retryCount = 0
        // Render through any gap to retain held notes, effects and stem phase.
        // Only the block containing the left cut needs to be moved in memory.
        while engine.manualRenderingSampleTime < frames.upperBound {
            try Task.checkCancellation()
            let start = engine.manualRenderingSampleTime
            let count = AVAudioFrameCount(min(4096, frames.upperBound - start))
            switch try engine.renderOffline(count, to: buffer) {
            case .success:
                retryCount = 0
                guard buffer.frameLength == count, engine.manualRenderingSampleTime == start + Int64(count) else {
                    throw MIDIComposerError.renderingFailed
                }
                if engine.manualRenderingSampleTime <= frames.lowerBound { continue }
                if start < frames.lowerBound {
                    guard let channels = buffer.floatChannelData else { throw MIDIComposerError.renderingFailed }
                    let discard = Int(frames.lowerBound - start)
                    let keep = Int(count) - discard
                    for channel in 0..<Int(buffer.format.channelCount) {
                        memmove(channels[channel], channels[channel].advanced(by: discard), keep * MemoryLayout<Float>.stride)
                    }
                    buffer.frameLength = AVAudioFrameCount(keep)
                }
                try file.write(from: buffer)
            case .cannotDoInCurrentContext:
                retryCount += 1
                if retryCount > 20 { throw MIDIComposerError.renderingFailed }
            case .insufficientDataFromInputNode: throw MIDIComposerError.renderingFailed
            case .error: throw MIDIComposerError.renderingFailed
            @unknown default: throw MIDIComposerError.renderingFailed
            }
        }
        try Task.checkCancellation()
    }

    // Only the live transport attaches this track. Offline renders use the instrument graph alone.
    nonisolated static func addClick(to sequencer: AVAudioSequencer, engine: AVAudioEngine,
                                     range: Range<Int>, loop: Bool, countIn: Int,
                                     meter: MIDIMeter = .common, song: MIDIComposition? = nil) throws -> AVMusicTrack {
        let sampler = try attachInstrument(MIDITrack(drums: true), to: engine)
        sampler.volume = 0.65
        let click = sequencer.createAndAppendTrack()
        click.destinationAudioUnit = sampler
        let meter = song?.meter ?? meter
        let window = PlaybackWindow(end: range.upperBound, start: range.lowerBound, cycle: loop ? range : nil,
                                    leadInBeats: countIn, meter: meter, song: song)
        writeClicks(click, from: window.range.lowerBound - window.padding, to: range.upperBound, window: window, meter: meter)
        click.lengthInBeats = window.length
        if loop {
            click.loopRange = AVMakeBeatRange(0, click.lengthInBeats)
            click.numberOfLoops = AVMusicTrackLoopCount.forever.rawValue
            click.isLoopingEnabled = true
        }
        return click
    }

    nonisolated private static func writeClicks(_ click: AVMusicTrack, from start: Int, to end: Int, window: PlaybackWindow, meter: MIDIMeter) {
        guard start < end else { return }
        var first = meter.beat(at: start)
        if meter.tick(atBeat: first) < start { first += 1 }
        for beat in first..<(meter.beat(at: end - 1) + 1) {
            let tick = meter.tick(atBeat: beat)
            let strong = meter.tick(atBar: meter.bar(at: tick)) == tick
            let event = AVMIDINoteEvent(channel: 0, key: strong ? 76 : 77,
                                        velocity: strong ? 110 : 84, duration: 0.06)
            click.addEvent(event, at: window.beat(at: tick))
        }
    }

    nonisolated static func makeGraph(_ composition: MIDIComposition, cycle: Range<Int>? = nil,
                                      start: Int = 0, leadInBeats: Int = 0, levels: MixerLevels? = nil,
                                      includeEmpty: Bool = false)
        throws -> (AVAudioEngine, AVAudioSequencer, [UUID: AVAudioUnitSampler]) {
        var instruments: [UUID: AVAudioUnitSampler] = [:]
        let engine = AVAudioEngine()
        engine.mainMixerNode.outputVolume = composition.outputVolume
        let sequencer = AVAudioSequencer(audioEngine: engine)
        sequencer.tempoTrack.addEvent(AVExtendedTempoEvent(tempo: Double(composition.bpm)), at: 0)
        let end = composition.endTick
        guard (0..<end).contains(start) else { throw MIDIComposerError.renderingFailed }
        let window = PlaybackWindow(end: end, start: start, cycle: cycle, leadInBeats: leadInBeats, meter: composition.meter, song: composition)
        for part in composition.tracks where includeEmpty || !part.notes.isEmpty {
            if levels?.offline == true { try Task.checkCancellation() }
            let sampler = try attachInstrument(part, to: engine, levels: levels)
            instruments[part.id] = sampler
            let track = sequencer.createAndAppendTrack()
            track.destinationAudioUnit = sampler
            window.write(part, to: track)
        }
        mix(composition, instruments: instruments)
        return (engine, sequencer, instruments)
    }
}

struct InstrumentMix: Equatable {
    let volume: Float
    let pan: Float
    let output: Float
    let equalizer: ChannelEQ?
    let outputEQ: ChannelEQ?

    init(_ part: MIDITrack, soloing: Bool = false, output: Float = 1, outputEQ: ChannelEQ? = nil) {
        volume = part.muted || (soloing && !part.solo) ? 0 : part.volume
        pan = part.pan
        self.output = output
        equalizer = part.equalizer
        self.outputEQ = outputEQ
    }
}

extension MIDIComposition {
    var monitorMix: InstrumentMix { InstrumentMix(current, soloing: soloing, output: outputVolume, outputEQ: outputEQ) }
}

@MainActor
final class MIDILivePiano {
    let activity = MIDIActivityStream()
    private var graph: (engine: AVAudioEngine, sampler: AVAudioUnitSampler)?

    private(set) var levels = MixerLevels()
    private var trackID: UUID?
    private(set) var expression = MIDIExpression()
    private var minimumReleases: [UInt8: ContinuousClock.Instant] = [:]
    private var pendingReleases: [UInt8: Task<Void, Never>] = [:]

    func prepare(_ part: MIDITrack, mix: InstrumentMix) throws {
        if let trackID, trackID != part.id { close() }
        if graph == nil {
            let engine = AVAudioEngine()
            graph = (engine, try attachInstrument(part, to: engine, levels: levels))
            levels.monitor(engine)
            trackID = part.id
        }
        apply(mix)
        try levels.checkInserts()
        if let graph, !graph.engine.isRunning {
            try graph.engine.start()
            setExpression(expression)
        }
    }

    func apply(_ mix: InstrumentMix) {
        guard let graph else { return }
        if let trackID { levels.apply(mix, to: trackID) }
        graph.sampler.volume = mix.volume
        graph.sampler.pan = mix.pan
        graph.engine.mainMixerNode.outputVolume = mix.output
    }

    func noteOn(_ pitch: UInt8, velocity: UInt8, pointer: Bool = false) throws {
        guard let graph else { throw MIDIComposerError.renderingFailed }
        if !graph.engine.isRunning {
            try graph.engine.start()
            setExpression(expression)
        }
        if let previous = pendingReleases.removeValue(forKey: pitch) {
            previous.cancel()
            release(pitch)
        }
        // Several crossed keys can arrive in one mouse event, before the next
        // audio render. Keep those attacks audible without retiming MIDI capture.
        minimumReleases[pitch] = pointer ? .now.advanced(by: .milliseconds(45)) : nil
        graph.sampler.startNote(pitch, withVelocity: velocity, onChannel: 0)
        activity.send(.note(pitch, velocity))
    }

    private func release(_ pitch: UInt8) {
        guard let graph else { return }
        graph.sampler.stopNote(pitch, onChannel: 0)
        activity.send(.note(pitch, 0))
    }

    func noteOff(_ pitch: UInt8) {
        guard let deadline = minimumReleases.removeValue(forKey: pitch), deadline > .now else {
            release(pitch)
            return
        }
        pendingReleases[pitch] = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            release(pitch)
            pendingReleases[pitch] = nil
        }
    }

    func setSustain(_ enabled: Bool) {
        let previous = expression[.sustain]
        expression[.sustain] = enabled ? 127 : 0
        guard let graph else { return }
        graph.sampler.sendController(64, withValue: UInt8(expression[.sustain]), onChannel: 0)
        if previous != expression[.sustain] { activity.send(.pedal(enabled)) }
    }

    func setExpression(_ value: MIDIExpression) {
        // Pedal ownership is merged separately across hardware and typing keys.
        let pedal = expression[.sustain]
        let previousBend = expression.bend
        for kind in MIDIControlPoint.Kind.allCases where kind != .bend && kind != .sustain {
            if let graph, value[kind] != kind.neutral || value[kind] != expression[kind] {
                graph.sampler.sendController(UInt8(kind.rawValue), withValue: UInt8(value[kind]), onChannel: 0)
                if value[kind] != expression[kind] { activity.send(.controller(kind, value[kind])) }
            }
        }
        expression = value
        expression[.sustain] = pedal
        graph?.sampler.sendPitchBend(value.pitchBendValue, onChannel: 0)
        if graph != nil, previousBend != value.bend { activity.send(.pitchBend(value.bend)) }
    }

    func silence() {
        for task in pendingReleases.values { task.cancel() }
        pendingReleases.removeAll()
        minimumReleases.removeAll()
        setExpression(MIDIExpression())
        setSustain(false)
        graph?.sampler.sendController(120, withValue: 0, onChannel: 0)
        if graph != nil { activity.send(.reset) }
    }

    func close() {
        silence()
        levels.stopAnalysis()
        graph?.engine.stop()
        graph = nil
        levels = MixerLevels()
        trackID = nil
    }
}

private nonisolated func attachInstrument(_ part: MIDITrack, to engine: AVAudioEngine, levels: MixerLevels? = nil) throws -> AVAudioUnitSampler {
    let soundBank = MIDIInstrument.soundBank
    guard part.customPatch != nil || FileManager.default.fileExists(atPath: soundBank.path) else {
        throw MIDIComposerError.soundBankMissing
    }
    // A live connection can render immediately. Load the bank off the graph
    // so the engine never renders a sampler while its patch is being replaced.
    // A failed load also leaves the mixer and its metering taps untouched.
    let sampler = AVAudioUnitSampler()
    try loadVoice(part, into: sampler)
    let destination = levels?.destination(part.id, in: engine) ?? engine.mainMixerNode
    engine.attach(sampler)
    engine.connect(sampler, to: destination, format: nil)
    return sampler
}

private nonisolated func loadVoice(_ part: MIDITrack, into sampler: AVAudioUnitSampler) throws {
    if let patch = part.customPatch { return try patch.load(part, into: sampler) }
    try sampler.loadSoundBankInstrument(at: MIDIInstrument.soundBank, program: part.program,
                                        bankMSB: part.drums ? 0x78 : 0x79, bankLSB: part.variation ?? 0)
}

extension MIDIComposition {
    enum ImportError: LocalizedError {
        case empty, unsupported, unsupportedMeter, unsupportedTempo, tooLong, tooManyTracks

        var errorDescription: String? {
            switch self {
            case .empty: "No supported MIDI notes or controller events were found."
            case .unsupported: "Choose a format 0 or 1 Standard MIDI file."
            case .unsupportedTempo: "This MIDI file contains an invalid tempo or a tempo outside 4–999 BPM."
            case .unsupportedMeter: "This MIDI file uses an invalid or unsupported time signature."
            case .tooManyTracks: "This file would exceed the project's MIDI track limit."
            case .tooLong: "The file exceeds the 1024-bar editing limit."
            }
        }
    }

    static func readMIDI(_ data: Data) throws -> MIDIComposition {
        guard data.count >= 14, data.starts(with: "MThd".utf8),
              data.dropFirst(8).starts(with: [0, 0]) || data.dropFirst(8).starts(with: [0, 1])
        else { throw ImportError.unsupported }
        let sequence = AVAudioSequencer(audioEngine: AVAudioEngine())
        let signatures = try data.midiSignatures()
        let meter = signatures.meter
        let maxQuarters = Double(meter.tick(atBar: 1024)) / Double(ticksPerBeat)
        try sequence.load(from: data, options: [])
        let range = AVMakeBeatRange(0, .greatestFiniteMagnitude)
        var parts = [MIDITrack]()
        var bars = 1
        let ppq = Double(ticksPerBeat)
        let titles = data.trackTitles(count: sequence.tracks.count)
        var separateControls = [UInt8: [MIDIControlPoint]]()
        for (index, track) in sequence.tracks.enumerated() {
            var channels = [UInt32: MIDITrack]()
            var controls = [UInt32: [MIDIControlPoint]]()
            guard (0...maxQuarters).contains(track.lengthInBeats) else { throw ImportError.tooLong }
            var invalid = false
            track.enumerateEvents(in: range) { event, time, _ in
                let beat = time.pointee
                guard (0...maxQuarters).contains(beat) else { invalid = true; return }
                let start = Int((beat * ppq).rounded())
                if let bend = event as? AVMIDIPitchBendEvent, bend.value < 16384 {
                    controls[bend.channel, default: []].append(
                        MIDIControlPoint(tick: start, kind: .bend, value: Int(bend.value) - 8192))
                }
                if let control = event as? AVMIDIControlChangeEvent, control.value < 128 {
                    switch control.messageType.rawValue {
                    case 0 where channels[control.channel]?.notes.isEmpty != false:
                        channels[control.channel, default: MIDITrack()].variation = UInt8(control.value)
                    case 121:
                        // Reset All Controllers leaves channel volume and pan unchanged.
                        for kind in [MIDIControlPoint.Kind.bend, .modulation, .expression, .sustain] {
                            controls[control.channel, default: []].append(
                                MIDIControlPoint(tick: start, kind: kind, value: kind.neutral))
                        }
                    default:
                        if let kind = MIDIControlPoint.Kind(rawValue: control.messageType.rawValue), kind != .bend {
                            controls[control.channel, default: []].append(
                                MIDIControlPoint(tick: start, kind: kind, value: Int(control.value)))
                        }
                    }
                }
                if let change = event as? AVMIDIProgramChangeEvent {
                    if channels[change.channel]?.notes.isEmpty != false {
                        channels[change.channel, default: MIDITrack()].program = UInt8(change.programNumber)
                    }
                }
                guard let note = event as? AVMIDINoteEvent, note.velocity > 0 else { return }
                guard (0...maxQuarters).contains(note.duration),
                      beat + note.duration <= maxQuarters else { invalid = true; return }
                let end = Int(((beat + note.duration) * ppq).rounded())
                let value = MIDINote(pitch: Int(note.key), startTick: start,
                                     durationTicks: max(1, end - start), velocity: Int(note.velocity))
                channels[note.channel, default: MIDITrack()].notes.append(value)
            }
            if invalid { throw ImportError.tooLong }
            for key in Set(channels.keys).union(controls.keys).sorted() {
                var part = channels[key] ?? MIDITrack()
                part.meter = meter
                part.controls = controls[key] ?? []
                guard !part.notes.isEmpty || !part.controls.isEmpty else { continue }
                if let title = titles[index] { part.rename(title) }
                part.drums = key == 9
                part.sourceChannel = UInt8(key)
                if part.notes.isEmpty {
                    separateControls[UInt8(key), default: []] += part.controls
                } else {
                    if part.variation == 0 || part.voice == nil { part.variation = nil }
                    if part.drums && part.voice == nil { part.program = 0 }
                }
                bars = max(bars, part.minimumBars, meter.bars(covering: Int((track.lengthInBeats * ppq).rounded())))
                parts.append(part)
            }
        }
        guard !parts.isEmpty else { throw ImportError.empty }
        // A controller-only track drives its channel's notes. Without a matching
        // instrument, keep it in the original track order with its own patch and title.
        if !separateControls.isEmpty {
            let instruments = Set(parts.filter { !$0.notes.isEmpty }.compactMap(\.sourceChannel))
            parts.removeAll { $0.notes.isEmpty && $0.sourceChannel.map(instruments.contains) == true }
            for i in parts.indices where !parts[i].notes.isEmpty {
                guard let channel = parts[i].sourceChannel, let points = separateControls[channel] else { continue }
                parts[i].controls = points + parts[i].controls
            }
        }
        guard parts.count < 65535 else { throw ImportError.tooManyTracks }
        guard bars <= 1024 else { throw ImportError.tooLong }
        let keys = signatures.keys
        if let last = signatures.markers.last { bars = max(bars, meter.bar(at: last.tick) + 1) }
        if let last = meter.changes.last { bars = max(bars, meter.bar(at: last.tick) + 1) }
        if let last = signatures.tempos.last { bars = max(bars, meter.bar(at: last.tick) + 1) }
        if let last = keys.last { bars = max(bars, meter.bar(at: last.tick) + 1) }
        guard bars <= 1024 else { throw ImportError.tooLong }
        var result = MIDIComposition(bpm: signatures.bpm, bars: bars, meter: meter)
        result.tempoEvents = signatures.tempos
        result.keyChanges = keys
        result.markers = signatures.markers
        result.tracks = parts
        return result
    }
}

struct MIDITake {
    let endTick: Int
    private(set) var controls: [MIDIControlPoint] = []
    private(set) var notes: [MIDINote] = []
    private var held: [Int: Int] = [:]
    private var deferred: Set<Int> = []
    private var sustaining = false
    private var recordPedal = false

    init(endTick: Int, recordPedal: Bool = false) {
        self.endTick = endTick
        self.recordPedal = recordPedal
    }

    init(bars: Int) {
        endTick = bars * MIDIComposition.ticksPerBar
    }

    mutating func receive(_ event: Event, at tick: Int) {
        let time = min(endTick, max(0, tick))
        switch event {
        case let .control(kind, value):
            guard time < endTick, kind.range.contains(value) else { return }
            controls.append(MIDIControlPoint(tick: time, kind: kind, value: value))
        case let .press(pitch, velocity):
            release(pitch, at: time)
            guard time < endTick else { return }
            held[pitch] = notes.count
            notes.append(MIDINote(pitch: pitch, startTick: time, durationTicks: 1, velocity: velocity))
        case let .lift(pitch):
            if sustaining { deferred.insert(pitch) }
            else { release(pitch, at: time) }
        case let .pedal(down):
            if recordPedal {
                receive(.control(.sustain, down ? 127 : 0), at: time)
                return
            }
            sustaining = down
            if !down {
                for pitch in deferred { release(pitch, at: time) }
            }
        }
    }

    enum Event: Equatable, Sendable {
        case press(Int, Int), lift(Int), pedal(Bool)
        case control(MIDIControlPoint.Kind, Int)
    }

    private mutating func release(_ pitch: Int, at tick: Int) {
        deferred.remove(pitch)
        guard let index = held.removeValue(forKey: pitch) else { return }
        notes[index].durationTicks = max(1, tick - notes[index].startTick)
    }

    func snapshot(at tick: Int) -> [MIDINote] {
        var copy = self
        for pitch in held.keys { copy.release(pitch, at: min(endTick, tick)) }
        return copy.notes
    }
}

extension MIDIComposition {
    mutating func quantize(_ ids: Set<UUID>, step: Int) {
        guard step > 0 else { return }
        correct(.time(TimeQuantizer(step: step)), selection: QuantizeSelection(notes: ids))
    }

    mutating func buildChord(from root: MIDINote, quality: ChordQuality) -> Set<UUID> {
        guard root.pitch + (quality.intervals.last ?? 0) <= 127 else { return [root.id] }
        var ids: Set<UUID> = [root.id]
        for interval in quality.intervals.dropFirst() {
            let pitch = root.pitch + interval
            if let existing = notes.first(where: { $0.pitch == pitch && $0.startTick == root.startTick }) {
                ids.insert(existing.id)
            } else {
                let note = MIDINote(pitch: pitch, startTick: root.startTick,
                                    durationTicks: root.durationTicks, velocity: root.velocity)
                tracks[active].notes.append(note)
                ids.insert(note.id)
            }
        }
        return ids
    }

    mutating func dragNotes(_ originals: [UUID: MIDINote], ticks: Int, semitones: Int,
                            pitchRange: ClosedRange<Int>, resizing: Bool, across: Bool = false) {
        guard let anchor = originals.keys.first else { return }
        if resizing {
            resizeNotes(originals, anchor: anchor, edge: .end, mode: .relative, ticks: ticks, across: across)
            return
        }
        let end = endTick
        var delta = ticks
        var transpose = semitones
        for note in originals.values {
            let lower = -note.startTick
            delta = min(end - note.startTick - note.durationTicks, max(lower, delta))
            transpose = min(pitchRange.upperBound - note.pitch, max(pitchRange.lowerBound - note.pitch, transpose))
        }
        editRollNotes(across: across) { current in
            guard var note = originals[current.id] else { return current }
            note.startTick += delta
            note.pitch += transpose
            return note
        }
    }
}

extension MIDIComposition {
    mutating func moveTrack(_ index: Int, to destination: Int) {
        guard tracks.indices.contains(index), tracks.indices.contains(destination) else { return }
        let selected = current.id
        let track = tracks.remove(at: index)
        tracks.insert(track, at: destination)
        active = tracks.firstIndex { $0.id == selected } ?? destination
    }

    mutating func duplicateTrack(_ index: Int) {
        var copy = tracks[index]
        copy.id = UUID()
        copy.regionLayout = copy.regionLayout?.map { original in
            var region = original
            region.id = UUID()
            return region
        }
        copy.notes = copy.notes.map { note in
            var duplicate = note
            duplicate.id = UUID()
            return duplicate
        }
        copy.accompaniment = tracks[index].accompaniment
        copy.performance = tracks[index].performance
        tracks.insert(copy, at: index + 1)
        active = index + 1
    }

    mutating func deleteTrack(_ index: Int) {
        let selected = current.id
        tracks.remove(at: index)
        if tracks.isEmpty { tracks.append(MIDITrack()) }
        active = tracks.firstIndex { $0.id == selected } ?? min(index, tracks.count - 1)
    }
}

@MainActor
final class MIDIWorkspace: ObservableObject {
    weak var undoManager: UndoManager?
    private var gestureStart: MIDIComposition?
    @Published private var song: MIDIComposition
    @Published private(set) var rejectedLoopEdits = 0

    var composition: MIDIComposition {
        get { song }
        set {
            // Drawing an extra note or controller in an existing loop can also
            // cross the expansion limit. Never publish the invalid intermediate.
            guard newValue.hasSafeLoopExpansion else {
                rejectedLoopEdits += 1
                return
            }
            let previous = song
            song = newValue
            if gestureStart == nil { registerChange(from: previous) }
        }
    }
    @Published private(set) var restoration = 0

    init(_ composition: MIDIComposition) {
        song = composition
    }

    func replaceProject(_ song: MIDIComposition) {
        gestureStart = composition
        composition = song
        gestureStart = nil
        undoManager?.removeAllActions(withTarget: self)
    }

    func editing(_ started: Bool) {
        if started {
            if gestureStart == nil { gestureStart = composition }
        } else if let initial = gestureStart {
            gestureStart = nil
            registerChange(from: initial)
        }
    }

    private func registerChange(from original: MIDIComposition) {
        guard original.projectNotes != composition.projectNotes ||
                original.sections != composition.sections || original.markers != composition.markers || original.tempoEvents != composition.tempoEvents ||
                original.meter != composition.meter || original.keyChanges != composition.keyChanges ||
                original.chords != composition.chords || original.bpm != composition.bpm || original.bars != composition.bars ||
                original.tracks != composition.tracks || original.stems != composition.stems ||
                original.outputVolume != composition.outputVolume || original.outputEQ != composition.outputEQ else { return }
        undoManager?.registerUndo(withTarget: self) { workspace in
            workspace.gestureStart = nil
            workspace.composition = original
            workspace.restoration += 1
        }
        undoManager?.setActionName("MIDI Edit")
    }
}

@MainActor
final class MIDINotePreview: ObservableObject {
    @Published private(set) var pitches = Set<Int>()
    let player = MIDILivePiano()
    private var voice: (UInt8, Bool, UInt8?, SoundBankPatch?)?
    private var releaseTask: Task<Void, Never>?

    func play(_ notes: [MIDINote], on track: MIDITrack, mix: InstrumentMix? = nil, held: Bool = false) throws {
        let instrument = (track.program, track.drums, track.variation, track.customPatch)
        if let voice, voice != instrument { close() }
        stop()
        guard !notes.isEmpty else { return }
        do {
            try player.prepare(track, mix: mix ?? InstrumentMix(track))
            voice = instrument
            for note in notes where pitches.insert(note.pitch).inserted {
                try player.noteOn(UInt8(note.pitch), velocity: UInt8(note.velocity))
            }
        } catch {
            close()
            throw error
        }
        if !held {
            releaseTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { self?.stop() }
            }
        }
    }

    func stop() {
        releaseTask?.cancel()
        releaseTask = nil
        for pitch in pitches { player.noteOff(UInt8(pitch)) }
        if !pitches.isEmpty { pitches.removeAll() }
    }

    func close() {
        stop()
        player.close()
        voice = nil
    }
}
