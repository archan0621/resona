import Foundation

/// Store the exact MIDI duration of a quarter note. BPM is the rounded editor value.
struct MIDITempoPoint: Codable, Hashable, Sendable {
    var tick: Int
    var microseconds: Int

    init(tick: Int, microseconds: Int) {
        self.tick = tick
        self.microseconds = microseconds
    }

    init(tick: Int, bpm: Int) {
        self.init(tick: tick, microseconds: bpm > 0 ? (60_000_000 + bpm / 2) / bpm : 0)
    }

    var bpm: Int { microseconds > 0 ? (60_000_000 + microseconds / 2) / microseconds : 0 }
    fileprivate var isSupported: Bool { (60_060...15_000_000).contains(microseconds) }
    fileprivate var isCanonical: Bool { self == Self(tick: tick, bpm: bpm) }
    fileprivate var secondsPerTick: Double {
        let quarter = isCanonical ? 60 / Double(bpm) : Double(microseconds) / 1_000_000
        return quarter / Double(MIDIComposition.ticksPerBeat)
    }

    static func valid(_ events: [Self], bpm: Int, limit: Int) -> Bool {
        guard (4...999).contains(bpm) else { return false }
        var previous = -1
        for point in events {
            guard point.tick > previous, point.tick < limit, point.isSupported else { return false }
            if point.tick == 0 && (point.bpm != bpm || point.isCanonical) { return false }
            previous = point.tick
        }
        return true
    }
}

struct MIDITempoMap: Hashable, Sendable {
    private struct Segment: Hashable, Sendable {
        let point: MIDITempoPoint
        let seconds: Double
        let secondsPerTick: Double
    }
    private let segments: [Segment]

    init(bpm: Int, events: [MIDITempoPoint]) {
        var opening = MIDITempoPoint(tick: 0, bpm: bpm)
        if let first = events.first, first.tick == 0 { opening = first }
        var previous = Segment(point: opening, seconds: 0, secondsPerTick: opening.secondsPerTick)
        var result = [previous]
        result.reserveCapacity(events.count + 1)
        for point in events where point.tick > 0 {
            let duration = Double(point.tick - previous.point.tick) * previous.secondsPerTick
            previous = Segment(point: point, seconds: previous.seconds + duration, secondsPerTick: point.secondsPerTick)
            result.append(previous)
        }
        segments = result
    }

    // Segment zero extends backwards through the count-in.
    private func segment(where started: (Segment) -> Bool) -> Segment {
        var low = 0
        var high = segments.count
        while high - low > 1 {
            let mid = (low + high) / 2
            if started(segments[mid]) { low = mid } else { high = mid }
        }
        return segments[low]
    }

    func bpm(at tick: Int) -> Int { segment { $0.point.tick <= tick }.point.bpm }
    func microseconds(at tick: Int) -> Int { segment { $0.point.tick <= tick }.point.microseconds }

    func seconds(at tick: Double) -> Double {
        let start = segment { Double($0.point.tick) <= tick }
        let delta = tick - Double(start.point.tick)
        return start.seconds + delta * start.secondsPerTick
    }

    func tick(at seconds: Double) -> Double {
        let start = segment { $0.seconds <= seconds }
        let delta = seconds - start.seconds
        return Double(start.point.tick) + delta / start.secondsPerTick
    }
}

extension MIDIComposition {
    var tempoMap: MIDITempoMap { MIDITempoMap(bpm: bpm, events: tempoEvents) }

    mutating func copyTempo(from song: MIDIComposition, in range: Range<Int>) {
        let opening = MIDITempoPoint(tick: 0, microseconds: song.tempoMap.microseconds(at: range.lowerBound))
        bpm = opening.bpm
        var events = opening.isCanonical ? [] : [opening]
        for point in song.tempoEvents where point.tick > range.lowerBound && point.tick < range.upperBound {
            events.append(MIDITempoPoint(tick: point.tick - range.lowerBound, microseconds: point.microseconds))
        }
        tempoEvents = events
    }
}

struct MIDIMeter: Codable, Hashable, Sendable {
    let numerator: Int
    let denominator: Int

    static let common = MIDIMeter(4, 4)
    static let presets: [MIDIMeter] = [
        .init(2, 2), .init(2, 4), .init(3, 4), .common, .init(5, 4), .init(7, 4),
        .init(3, 8), .init(5, 8), .init(6, 8), .init(7, 8), .init(9, 8), .init(12, 8)
    ]
    static let maxBarTicks = MIDIMeter(16, 2).barTicks

    var beatTicks: Int { MIDIComposition.ticksPerBeat * 4 / denominator }
    var barTicks: Int { numerator * beatTicks }
    var title: String { "\(numerator)/\(denominator)" }

    func position(_ tick: Int) -> String {
        let beat = tick / beatTicks
        let offset = tick % beatTicks
        return "\(beat / numerator + 1).\(beat % numerator + 1)" + (offset == 0 ? "" : " +\(offset)t")
    }

    fileprivate static func valid(_ numerator: Int, _ denominator: Int) -> Bool {
        (1...16).contains(numerator) && [2, 4, 8, 16].contains(denominator)
    }

    init(_ numerator: Int, _ denominator: Int) {
        precondition(Self.valid(numerator, denominator))
        self.numerator = numerator
        self.denominator = denominator
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let n = try values.decode(Int.self, forKey: .numerator)
        let d = try values.decode(Int.self, forKey: .denominator)
        guard Self.valid(n, d) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                     debugDescription: "Unsupported time signature."))
        }
        self.init(n, d)
    }
}

struct MIDIKeySignature: Hashable, Codable, Sendable {
    let fifths: Int
    let minor: Bool
    var root: Int { (fifths * 7 + (minor ? 9 : 0) + 60) % 12 }
    var tonic: String {
        let majorNames = ["C♭", "G♭", "D♭", "A♭", "E♭", "B♭", "F", "C", "G", "D", "A", "E", "B", "F♯", "C♯"]
        let minorNames = ["A♭", "E♭", "B♭", "F", "C", "G", "D", "A", "E", "B", "F♯", "C♯", "G♯", "D♯", "A♯"]
        return (minor ? minorNames : majorNames)[fifths + 7]
    }
    var name: String { tonic + (minor ? " Minor" : " Major") }
    var shortName: String { tonic + (minor ? "m" : "") }

    static func choices(minor: Bool) -> [Self] {
        (-7...7).map { Self(fifths: $0, minor: minor) }.sorted {
            $0.root == $1.root ? abs($0.fifths) < abs($1.fifths) : $0.root < $1.root
        }
    }
}

struct KeyChange: Equatable, Codable, Sendable {
    var tick: Int
    var key: MIDIKeySignature

    static func valid(_ changes: [Self], limit: Int) -> Bool {
        var previous = -1
        for item in changes {
            guard item.tick > previous, item.tick < limit, (-7...7).contains(item.key.fifths) else { return false }
            previous = item.tick
        }
        return true
    }
}

extension MIDIComposition {
    func key(at tick: Int) -> MIDIKeySignature? {
        keyChanges.last { $0.tick <= tick }?.key
    }

    mutating func setKey(_ key: MIDIKeySignature?, at tick: Int) {
        guard (0..<endTick).contains(tick) else { return }
        keyChanges.removeAll { $0.tick == tick }
        if let key {
            keyChanges.append(KeyChange(tick: tick, key: key))
            keyChanges.sort { $0.tick < $1.tick }
        }
    }

    func keys(in range: Range<Int>) -> [KeyChange] {
        var result = [KeyChange]()
        if let current = key(at: range.lowerBound) { result.append(KeyChange(tick: 0, key: current)) }
        for change in keyChanges where change.tick > range.lowerBound && change.tick < range.upperBound {
            result.append(KeyChange(tick: change.tick - range.lowerBound, key: change.key))
        }
        return result
    }
}

// Parse only event boundaries. Text and SysEx payloads may contain signature-like bytes.
extension Data {
    func midiKeys() -> [KeyChange] { (try? midiSignatures().keys) ?? [] }
    func midiMeter() throws -> MIDIMeter { try midiSignatures().meter }

    func midiSignatures() throws -> (meter: MIDIMeter, keys: [KeyChange], bpm: Int, tempos: [MIDITempoPoint]) {
        var input = self[...]
        func read(_ length: Int) -> Int? {
            guard input.count >= length else { return nil }
            defer { input = input.dropFirst(length) }
            return input.prefix(length).reduce(0) { ($0 << 8) | Int($1) }
        }
        guard read(4) == 0x4D546864, let header = read(4), header >= 6,
              let format = read(2), format <= 1, let count = read(2), count > 0,
              let division = read(2), (1...32767).contains(division) else {
            throw MIDIComposition.ImportError.unsupported
        }
        input = input.dropFirst(header - 6)
        var keys = [KeyChange]()
        var tempos = [Int: MIDITempoPoint]()
        var meter: MIDIMeter?
        var atStart = false
        for _ in 0..<count {
            guard read(4) == 0x4D54726B, let size = read(4), size <= input.count else {
                throw MIDIComposition.ImportError.unsupported
            }
            let events = try input.prefix(size).signatureEvents(division: division, meter: &meter,
                                                               atStart: &atStart, tempos: &tempos)
            if keys.isEmpty { keys = events }
            input = input.dropFirst(size)
        }
        // A later first change would replace the implicit opening 4/4.
        let resolved = meter ?? .common
        guard atStart || resolved == .common else { throw MIDIComposition.ImportError.unsupportedMeter }
        let opening = tempos[0] ?? MIDITempoPoint(tick: 0, bpm: 120)
        if opening.isCanonical { tempos.removeValue(forKey: 0) }
        return (resolved, keys, opening.bpm, tempos.values.sorted { $0.tick < $1.tick })
    }

    private func signatureEvents(division: Int, meter: inout MIDIMeter?, atStart: inout Bool,
                                 tempos: inout [Int: MIDITempoPoint]) throws -> [KeyChange] {
        var bytes = self[...]
        func projectTick(_ position: Int) throws -> Int {
            guard position < division * 1024 * MIDIMeter.maxBarTicks / MIDIComposition.ticksPerBeat else {
                throw MIDIComposition.ImportError.tooLong
            }
            return (position * MIDIComposition.ticksPerBeat + division / 2) / division
        }
        func variable() -> Int? {
            var result = 0
            for _ in 0..<4 {
                guard let byte = bytes.popFirst() else { return nil }
                result = (result << 7) | Int(byte & 127)
                if byte < 128 { return result }
            }
            return nil
        }
        var keys = [KeyChange]()
        var status: UInt8 = 0
        var position = 0
        while !bytes.isEmpty {
            guard let delta = variable(), let first = bytes.first else { throw MIDIComposition.ImportError.unsupported }
            position += delta
            if first >= 128 { status = bytes.removeFirst() }
            switch status {
            case 0x80...0xEF:
                let length = (0xC0...0xDF).contains(status) ? 1 : 2
                guard bytes.count >= length, bytes.prefix(length).allSatisfy({ $0 < 128 }) else {
                    throw MIDIComposition.ImportError.unsupported
                }
                bytes = bytes.dropFirst(length)
            case 0xFF:
                guard let type = bytes.popFirst() else { throw MIDIComposition.ImportError.unsupported }
                guard let length = variable(), length <= bytes.count else {
                    if type == 0x58 { throw MIDIComposition.ImportError.unsupportedMeter }
                    if type == 0x51 { throw MIDIComposition.ImportError.unsupportedTempo }
                    throw MIDIComposition.ImportError.unsupported
                }
                if type == 0x2F { return keys }
                if type == 0x51 {
                    guard length == 3 else { throw MIDIComposition.ImportError.unsupportedTempo }
                    let duration = bytes.prefix(3).reduce(0) { ($0 << 8) | Int($1) }
                    let point = MIDITempoPoint(tick: try projectTick(position), microseconds: duration)
                    guard point.isSupported else { throw MIDIComposition.ImportError.unsupportedTempo }
                    // Track order, then event order, breaks ties at the same project tick.
                    tempos[point.tick] = point
                }
                if type == 0x58 {
                    guard length == 4 else { throw MIDIComposition.ImportError.unsupportedMeter }
                    let numerator = Int(bytes[bytes.startIndex])
                    let exponent = Int(bytes[bytes.startIndex + 1])
                    guard (1...4).contains(exponent), MIDIMeter.valid(numerator, 1 << exponent) else {
                        throw MIDIComposition.ImportError.unsupportedMeter
                    }
                    let signature = MIDIMeter(numerator, 1 << exponent)
                    if let meter, meter != signature { throw MIDIComposition.ImportError.unsupportedMeter }
                    meter = signature
                    if position == 0 { atStart = true }
                }
                if type == 0x59, length == 2 {
                    let fifths = Int(Int8(bitPattern: bytes[bytes.startIndex]))
                    let mode = bytes[bytes.startIndex + 1]
                    if (-7...7).contains(fifths), mode <= 1 {
                        let tick = try projectTick(position)
                        if keys.last?.tick == tick { keys.removeLast() }
                        keys.append(KeyChange(tick: tick, key: MIDIKeySignature(fifths: fifths, minor: mode == 1)))
                    }
                }
                bytes = bytes.dropFirst(length)
                status = 0
            case 0xF0, 0xF7:
                guard let length = variable(), length <= bytes.count else { throw MIDIComposition.ImportError.unsupported }
                bytes = bytes.dropFirst(length)
                status = 0
            default: throw MIDIComposition.ImportError.unsupported
            }
        }
        return keys
    }
}

struct KeyEstimate: Identifiable {
    let key: MIDIKeySignature
    let coverage: Double
    let score: Double
    var id: MIDIKeySignature { key }

    // Duration-weighted pitch classes favor stable chord tones. A closing bass
    // note helps distinguish relative keys that share the same scale tones.
    static func rank(_ notes: [MIDINote]) -> [Self] {
        var histogram = Array(repeating: 0.0, count: 12)
        var lastOnset = -1
        var lastBass = 128
        for note in notes {
            histogram[note.pitch % 12] += Double(note.durationTicks)
            if note.startTick > lastOnset {
                lastOnset = note.startTick
                lastBass = note.pitch
            } else if note.startTick == lastOnset {
                lastBass = min(lastBass, note.pitch)
            }
        }
        let total = histogram.reduce(0, +)
        guard total > 0, histogram.filter({ $0 > 0 }).count >= 3 else { return [] }
        var estimates = [Self]()
        for minor in [false, true] {
            var seen = Set<Int>()
            let profile: [Double] = minor
                ? [1, 0, 0.4, 0.78, 0, 0.52, 0, 0.8, 0.51, 0, 0.45, 0.28]
                : [1, 0, 0.47, 0, 0.73, 0.56, 0, 0.8, 0, 0.46, 0, 0.35]
            for key in MIDIKeySignature.choices(minor: minor) where seen.insert(key.root).inserted {
                let scale = ScaleQuantizer(root: key.root, scale: minor ? .minor : .major)
                var coverage = 0.0
                var affinity = 0.0
                for pitch in 0..<12 {
                    let weight = histogram[pitch] / total
                    if scale.contains(pitch) { coverage += weight }
                    affinity += weight * profile[(pitch + 12 - key.root) % 12]
                }
                let cadence = lastBass % 12 == key.root ? 0.08 : 0
                estimates.append(Self(key: key, coverage: min(1, coverage), score: affinity + 0.6 * coverage + cadence))
            }
        }
        return estimates.sorted { $0.score > $1.score }
    }
}

extension MIDIComposition {
    var keyEstimates: [KeyEstimate] {
        let events = tracks.filter { !$0.drums }.flatMap(\.playbackNotes)
        return KeyEstimate.rank(events.isEmpty ? chords.flatMap { $0.notes() } : events)
    }
}
