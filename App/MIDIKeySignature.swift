import Foundation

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
        guard (0..<(bars * Self.ticksPerBar)).contains(tick) else { return }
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

// Read key signatures at event boundaries. Channel events may omit a repeated status byte.
extension Data {
    func midiKeys() -> [KeyChange] {
        var input = self[...]
        func read(_ length: Int) -> Int? {
            guard input.count >= length else { return nil }
            defer { input = input.dropFirst(length) }
            return input.prefix(length).reduce(0) { ($0 << 8) | Int($1) }
        }
        guard read(4) == 0x4D546864, let header = read(4), header >= 6,
              let format = read(2), let count = read(2), let division = read(2), (1...32767).contains(division) else { return [] }
        input = input.dropFirst(header - 6)
        for _ in 0..<count {
            guard read(4) == 0x4D54726B, let size = read(4), size <= input.count else { return [] }
            let keys = input.prefix(size).keyEvents(division: division)
            if !keys.isEmpty || format == 0 { return keys }
            input = input.dropFirst(size)
        }
        return []
    }

    private func keyEvents(division: Int) -> [KeyChange] {
        var bytes = self[...]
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
        while let delta = variable(), let first = bytes.first {
            position += delta
            guard position < division * 4096 else { break }
            if first >= 128 { status = bytes.removeFirst() }
            switch status {
            case 0x80...0xEF:
                bytes = bytes.dropFirst((0xC0...0xDF).contains(status) ? 1 : 2)
            case 0xFF:
                guard let type = bytes.popFirst(), type != 0x2F,
                      let length = variable(), length <= bytes.count else { return keys }
                if type == 0x59, length == 2 {
                    let fifths = Int(Int8(bitPattern: bytes[bytes.startIndex]))
                    let mode = bytes[bytes.startIndex + 1]
                    if (-7...7).contains(fifths), mode <= 1 {
                        let tick = (position * MIDIComposition.ticksPerBeat + division / 2) / division
                        guard tick < 1024 * MIDIComposition.ticksPerBar else { return keys }
                        if keys.last?.tick == tick { keys.removeLast() }
                        keys.append(KeyChange(tick: tick, key: MIDIKeySignature(fifths: fifths, minor: mode == 1)))
                    }
                }
                bytes = bytes.dropFirst(length)
                status = 0
            case 0xF0, 0xF7:
                guard let length = variable(), length <= bytes.count else { return keys }
                bytes = bytes.dropFirst(length)
                status = 0
            default: return keys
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
