import Foundation

struct MIDIMeterChange: Codable, Hashable, Sendable {
    let tick: Int
    let meter: MIDIMeter
}

struct MIDIMeter: Codable, Hashable, Sendable {
    let numerator: Int
    let denominator: Int
    let changes: [MIDIMeterChange]
    private let changeBars: [Int]
    let changeBeats: [Int]
    private enum CodingKeys: CodingKey { case numerator, denominator, changes }

    static let common = MIDIMeter(4, 4)
    static let presets: [MIDIMeter] = [
        .init(2, 2), .init(2, 4), .init(3, 4), .common, .init(5, 4), .init(7, 4),
        .init(3, 8), .init(5, 8), .init(6, 8), .init(7, 8), .init(9, 8), .init(12, 8)
    ]
    static let maxBarTicks = MIDIMeter(16, 2).barTicks

    var beatTicks: Int { MIDIComposition.ticksPerBeat * 4 / denominator }
    var barTicks: Int { numerator * beatTicks }
    var title: String { "\(numerator)/\(denominator)" }

    func lastIndex(where included: (Int) -> Bool) -> Int? {
        var low = 0
        var high = changes.count
        while low < high {
            let mid = (low + high) / 2
            if included(mid) { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }

    func at(_ tick: Int) -> MIDIMeter {
        if changes.isEmpty { return self }
        if let i = lastIndex(where: { changes[$0].tick <= tick }) { return changes[i].meter }
        return MIDIMeter(numerator, denominator)
    }

    func bar(at tick: Int) -> Int {
        if tick < 0 { return (tick + 1) / barTicks - 1 }
        guard let i = lastIndex(where: { changes[$0].tick <= tick }) else { return tick / barTicks }
        return changeBars[i] + (tick - changes[i].tick) / changes[i].meter.barTicks
    }

    func tick(atBar bar: Int) -> Int {
        guard let i = lastIndex(where: { changeBars[$0] <= bar }) else { return bar * barTicks }
        return changes[i].tick + (bar - changeBars[i]) * changes[i].meter.barTicks
    }

    func bars(covering end: Int) -> Int { end <= 0 ? 0 : bar(at: end - 1) + 1 }

    func range(ofBar bar: Int) -> Range<Int> { tick(atBar: bar)..<tick(atBar: bar + 1) }

    /// Move the anchor's grid line, preserving the note's offset from that line.
    /// A partial cell at a downbeat uses its actual width in either direction.
    func dragDelta(_ distance: Double, from tick: Int, step: Int) -> Int {
        guard tick >= 0, step > 0, distance.isFinite, distance != 0 else { return 0 }
        let limit = self.tick(atBar: 1024)
        guard tick <= limit else { return 0 }
        let origin = cell(at: tick, step: step).lowerBound
        let target = Double(origin) + distance
        if target <= 0 { return -origin }
        if target >= Double(limit) { return limit - origin }
        let destination = cell(at: Int(target), step: step)
        let middle = Double(destination.lowerBound) + Double(destination.count) / 2
        let forward = target > middle || (target == middle && distance > 0)
        return (forward ? destination.upperBound : destination.lowerBound) - origin
    }

    func position(_ tick: Int) -> String {
        let bar = bar(at: tick)
        let unit = at(tick).beatTicks
        let local = tick - self.tick(atBar: bar)
        let offset = local % unit
        return "\(bar + 1).\(local / unit + 1)" + (offset == 0 ? "" : " +\(offset)t")
    }

    func excerpt(in range: Range<Int>) -> MIDIMeter {
        let first = at(range.lowerBound)
        let points = changes.compactMap { point -> MIDIMeterChange? in
            guard point.tick > range.lowerBound, point.tick < range.upperBound else { return nil }
            return MIDIMeterChange(tick: point.tick - range.lowerBound, meter: point.meter)
        }
        return MIDIMeter(first.numerator, first.denominator, changes: points)
    }

    func setting(_ signature: MIDIMeter?, at tick: Int) -> MIDIMeter? {
        guard tick >= 0, signature?.changes.isEmpty != false else { return nil }
        if tick == 0 {
            guard let signature else { return nil }
            return MIDIMeter(checking: signature.numerator, signature.denominator, changes: changes)
        }
        var points = changes
        let index = points.firstIndex { $0.tick >= tick } ?? points.count
        if index < points.count, points[index].tick == tick {
            points.remove(at: index)
        } else if signature == nil { return nil }
        if let signature { points.insert(.init(tick: tick, meter: signature), at: index) }
        return MIDIMeter(checking: numerator, denominator, changes: points)
    }

    func moving(from source: Int, to tick: Int) -> MIDIMeter? {
        guard tick > 0, source != tick,
              let index = lastIndex(where: { changes[$0].tick <= source }),
              changes[index].tick == source else { return nil }
        // Removing the signature alone could expand the remaining timeline
        // beyond 1024 bars even when the completed move is within the limit.
        var points = changes
        let moved = points.remove(at: index)
        let destination = points.firstIndex { $0.tick >= tick } ?? points.count
        guard destination == points.count || points[destination].tick != tick else { return nil }
        points.insert(.init(tick: tick, meter: moved.meter), at: destination)
        return MIDIMeter(checking: numerator, denominator, changes: points)
    }

    fileprivate static func valid(_ numerator: Int, _ denominator: Int) -> Bool {
        (1...16).contains(numerator) && [2, 4, 8, 16].contains(denominator)
    }

    init(_ numerator: Int, _ denominator: Int, changes: [MIDIMeterChange] = []) {
        guard let meter = Self(checking: numerator, denominator, changes: changes) else {
            preconditionFailure("Invalid time signature timeline")
        }
        self = meter
    }

    fileprivate init?(checking numerator: Int, _ denominator: Int, changes: [MIDIMeterChange]) {
        guard Self.valid(numerator, denominator), changes.count < 1024 else { return nil }
        var bars = [Int]()
        var beats = [Int]()
        var previous = 0
        var beat = MIDIComposition.ticksPerBeat * 4 / denominator
        var length = numerator * beat
        for change in changes {
            guard change.meter.changes.isEmpty, change.tick > previous,
                  change.tick < 1024 * Self.maxBarTicks else { return nil }
            // An off-grid signature closes the preceding bar early.
            let bar = (bars.last ?? 0) + (change.tick - previous + length - 1) / length
            guard bar < 1024 else { return nil }
            bars.append(bar)
            beats.append((beats.last ?? 0) + (change.tick - previous + beat - 1) / beat)
            previous = change.tick
            length = change.meter.barTicks
            beat = change.meter.beatTicks
        }
        self.numerator = numerator
        self.denominator = denominator
        self.changes = changes
        changeBars = bars
        changeBeats = beats
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(numerator, forKey: .numerator)
        try values.encode(denominator, forKey: .denominator)
        if !changes.isEmpty { try values.encode(changes, forKey: .changes) }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let n = try values.decode(Int.self, forKey: .numerator)
        let d = try values.decode(Int.self, forKey: .denominator)
        let changes = try values.decodeIfPresent([MIDIMeterChange].self, forKey: .changes) ?? []
        guard let meter = Self(checking: n, d, changes: changes) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                     debugDescription: "Unsupported time signature."))
        }
        self = meter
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

    func midiSignatures() throws -> (meter: MIDIMeter, keys: [KeyChange], bpm: Int,
                                     tempos: [MIDITempoPoint], markers: [MIDIMarker]) {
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
        var keys = [Int: KeyChange]()
        var markers = [Int: MIDIMarker]()
        var tempos = [Int: MIDITempoPoint]()
        var meters = [Int: MIDIMeter]()
        for _ in 0..<count {
            guard read(4) == 0x4D54726B, let size = read(4), size <= input.count else {
                throw MIDIComposition.ImportError.unsupported
            }
            let events = try input.prefix(size).signatureEvents(division: division, meters: &meters, tempos: &tempos)
            // Each track has already resolved ties to its last valid event.
            // Prefer the conductor, then the earliest track containing that tick.
            for event in events.keys where keys[event.tick] == nil { keys[event.tick] = event }
            for event in events.markers where markers[event.tick] == nil { markers[event.tick] = event }
            input = input.dropFirst(size)
        }
        let first = meters.removeValue(forKey: 0) ?? .common
        var changes = [MIDIMeterChange]()
        for (tick, signature) in meters.sorted(by: { $0.key < $1.key }) {
            let previous = changes.last?.meter ?? first
            let distance = tick - (changes.last?.tick ?? 0)
            if signature == previous && distance.isMultiple(of: previous.barTicks) { continue }
            changes.append(.init(tick: tick, meter: signature))
        }
        guard let resolved = MIDIMeter(checking: first.numerator, first.denominator, changes: changes) else {
            throw MIDIComposition.ImportError.tooLong
        }
        let opening = tempos[0] ?? MIDITempoPoint(tick: 0, bpm: 120)
        if opening.isCanonical { tempos.removeValue(forKey: 0) }
        return (resolved, keys.values.sorted { $0.tick < $1.tick },
                opening.bpm, tempos.values.sorted { $0.tick < $1.tick },
                markers.values.sorted { $0.tick < $1.tick })
    }

    private func markerName() -> String {
        // Bound decoding work without splitting a UTF-8 scalar at the byte limit.
        let limit = 255
        var size = Swift.min(count, limit)
        if count > size {
            while size > limit - 3 && self[startIndex + size] & 0xc0 == 0x80 { size -= 1 }
        }
        let payload = prefix(size)
        let name = String(data: payload, encoding: .utf8)
            ?? String(data: payload, encoding: .isoLatin1)
            ?? String(decoding: payload, as: UTF8.self)
        return MIDIMarker.clean(name)
    }

    private func signatureEvents(division: Int, meters: inout [Int: MIDIMeter],
                                 tempos: inout [Int: MIDITempoPoint]) throws -> (keys: [KeyChange], markers: [MIDIMarker]) {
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
        var markers = [MIDIMarker]()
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
                if type == 0x2F { return (keys, markers) }
                if type == 0x06 {
                    let tick = try projectTick(position)
                    if markers.last?.tick == tick { markers.removeLast() }
                    markers.append(MIDIMarker(tick: tick, name: bytes.prefix(length).markerName()))
                }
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
                    let tick = try projectTick(position)
                    if let existing = meters[tick], existing != signature {
                        throw MIDIComposition.ImportError.unsupportedMeter
                    }
                    meters[tick] = signature
                    guard meters.count <= 1024 else { throw MIDIComposition.ImportError.tooLong }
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
        return (keys, markers)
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
