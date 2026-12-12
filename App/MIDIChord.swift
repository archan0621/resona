import Foundation

enum ChordQuality: String, CaseIterable, Codable {
    case major = "Major", minor = "Minor", diminished = "Diminished", augmented = "Augmented"
    case sus2 = "Sus2", sus4 = "Sus4", dominant7 = "7", major7 = "Maj7", minor7 = "Min7"

    case diminished7 = "Dim7", halfDiminished = "Min7♭5", minorMajor7 = "MinMaj7"
    case sixth = "6", minor6 = "Min6", sevenSus4 = "7sus4", sevenFlat5 = "7♭5", sevenSharp5 = "7♯5"
    case add9 = "Add9", minorAdd9 = "MinAdd9", ninth = "9", major9 = "Maj9", minor9 = "Min9"
    case flat9 = "7♭9", sharp9 = "7♯9", sixNine = "6/9", minor11 = "Min11", thirteenth = "13"

    var symbol: String {
        switch self {
        case .major: ""
        case .minor: "m"
        case .diminished: "dim"
        case .augmented: "aug"
        case .halfDiminished: "m7♭5"
        case .minorMajor7: "mMaj7"
        default: rawValue.replacingOccurrences(of: "Min", with: "m").lowercased()
        }
    }

    var intervals: [Int] {
        switch self {
        case .major: [0, 4, 7]
        case .minor: [0, 3, 7]
        case .diminished: [0, 3, 6]
        case .augmented: [0, 4, 8]
        case .sus2: [0, 2, 7]
        case .sus4: [0, 5, 7]
        case .dominant7: [0, 4, 7, 10]
        case .major7: [0, 4, 7, 11]
        case .minor7: [0, 3, 7, 10]
        case .diminished7: [0, 3, 6, 9]
        case .halfDiminished: [0, 3, 6, 10]
        case .minorMajor7: [0, 3, 7, 11]
        case .sixth: [0, 4, 7, 9]
        case .minor6: [0, 3, 7, 9]
        case .sevenSus4: [0, 5, 7, 10]
        case .sevenFlat5: [0, 4, 6, 10]
        case .sevenSharp5: [0, 4, 8, 10]
        case .add9: [0, 4, 7, 14]
        case .minorAdd9: [0, 3, 7, 14]
        case .ninth: [0, 4, 7, 10, 14]
        case .major9: [0, 4, 7, 11, 14]
        case .minor9: [0, 3, 7, 10, 14]
        case .flat9: [0, 4, 7, 10, 13]
        case .sharp9: [0, 4, 7, 10, 15]
        case .sixNine: [0, 4, 7, 9, 14]
        case .minor11: [0, 3, 7, 10, 14, 17]
        case .thirteenth: [0, 4, 7, 10, 14, 21]
        }
    }
}

struct MIDIChord: Equatable, Codable, Sendable {
    let root: Int
    let quality: ChordQuality
    let bass: Int

    // Preserve every exact interpretation. Prefer a root-position reading when possible.
    private static let vocabulary: [Int: [(Int, ChordQuality)]] = {
        var table = [Int: [(Int, ChordQuality)]]()
        for quality in ChordQuality.allCases {
            for root in 0..<12 {
                let mask = quality.intervals.reduce(0) { $0 | (1 << (($1 + root) % 12)) }
                table[mask, default: []].append((root, quality))
            }
        }
        return table
    }()

    static func matches(_ pitches: some Sequence<Int>) -> [Self] {
        var mask = 0
        var lowest = 128
        for pitch in pitches {
            guard (0...127).contains(pitch) else { return [] }
            lowest = min(lowest, pitch)
            mask |= 1 << (pitch % 12)
        }
        let bass = lowest % 12
        return (vocabulary[mask] ?? []).map { Self(root: $0.0, quality: $0.1, bass: bass) }
            .sorted { $0.root == bass && $1.root != bass }
    }

    var name: String {
        let roots = ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        let title = roots[root] + quality.symbol
        guard root != bass else { return title }
        let interval = (bass - root + 12) % 12
        if !quality.intervals.contains(where: { $0 % 12 == interval }) { return title + "/" + roots[bass] }
        let letters = ["C", "D", "E", "F", "G", "A", "B"]
        let naturals = [0, 2, 4, 5, 7, 9, 11]
        let rootLetter = letters.firstIndex { roots[root].hasPrefix($0) } ?? 0
        var degree = [0, 1, 1, 2, 2, 3, 4, 4, 4, 5, 6, 6][interval]
        if interval == 9 && quality == .diminished7 { degree = 6 }
        if interval == 3 && quality == .sharp9 { degree = 1 }
        let letter = (rootLetter + degree) % 7
        let delta = (bass - naturals[letter] + 12) % 12
        let suffix = [0: "", 1: "♯", 2: "𝄪", 10: "𝄫", 11: "♭"][delta]
        return title + "/" + (suffix.map { letters[letter] + $0 } ?? roots[bass])
    }
}

struct ChordInput: Equatable {
    private(set) var velocities = [Int: Int]()
    private var sustained = Set<Int>()
    private var pedal = false

    mutating func receive(_ event: MIDITake.Event) {
        switch event {
        case .control: break
        case .press(let pitch, let velocity):
            sustained.remove(pitch)
            velocities[pitch] = velocity
        case .lift(let pitch):
            if pedal { sustained.insert(pitch) }
            else { velocities[pitch] = nil }
        case .pedal(let down):
            pedal = down
            if !down {
                for pitch in sustained { velocities[pitch] = nil }
                sustained.removeAll()
            }
        }
    }

    var label: String {
        if let chord = MIDIChord.matches(velocities.keys).first { return chord.name }
        return velocities.keys.sorted().map(MIDINote.name).joined(separator: " ")
    }
}

extension MIDITrack {
    func selectedChords(_ ids: Set<UUID>) -> [MIDIChord] {
        guard !drums, ids.count >= 3 else { return [] }
        let group = notes.filter { ids.contains($0.id) }
        guard let start = group.map(\.startTick).max(),
              group.allSatisfy({ $0.startTick + $0.durationTicks > start }) else { return [] }
        return MIDIChord.matches(group.map(\.pitch))
    }

    func chord(at tick: Int) -> MIDIChord? {
        guard !drums else { return nil }
        let loop = loopedRegions.first { $0.ticks.contains(tick) }
        let source = loop.map { $0.startTick + (tick - $0.startTick) % $0.sourceLength } ?? tick
        return MIDIChord.matches(notes.lazy.compactMap { note -> Int? in
            let time = loop?.ticks.contains(note.startTick) == true ? source : tick
            guard note.startTick <= time, time < note.startTick + note.durationTicks,
                  !self.isSilenced(note) else { return nil }
            return note.pitch
        }).first
    }

    /// Move one outside voice by octaves, retaining event timing, identity and dynamics.
    mutating func invert(_ ids: Set<UUID>, up: Bool) -> Bool {
        guard !selectedChords(ids).isEmpty else { return false }
        let group = notes.filter { ids.contains($0.id) }.sorted { $0.pitch < $1.pitch }
        guard let low = group.first, let high = group.last else { return false }
        let moving = up ? low : high
        let shift = 12 * ((high.pitch - low.pitch) / 12 + 1)
        let pitch = moving.pitch + (up ? shift : -shift)
        guard (0...127).contains(pitch), let index = notes.firstIndex(where: { $0.id == moving.id }),
              !notes.contains(where: {
                  $0.pitch == pitch && $0.startTick < moving.startTick + moving.durationTicks &&
                  moving.startTick < $0.startTick + $0.durationTicks
              }) else { return false }
        notes[index].pitch = pitch
        return true
    }
}

struct MIDIStepInput {
    private(set) var pending = [Int: Int]()

    mutating func receive(_ event: MIDITake.Event, sounding: ChordInput) -> [Int: Int]? {
        if case .press(let pitch, let velocity) = event { pending[pitch] = velocity }
        guard sounding.velocities.isEmpty, !pending.isEmpty else { return nil }
        defer { cancel() }
        return pending
    }

    mutating func cancel() { pending.removeAll() }
}

extension MIDIComposition {
    // The longest step is a dotted whole note, independent of bar length.
    private static var maximumStepLength: Int { ticksPerBeat * 6 }

    /// Commit the entire voicing or leave the song unchanged. An empty step is a rest.
    mutating func insertStep(_ velocities: [Int: Int], at tick: Int, length: Int,
                             duration: Int? = nil) -> Set<UUID>? {
        let limit = meter.tick(atBar: 1024)
        let sounding = duration ?? length
        guard (1...Self.maximumStepLength).contains(length), (1...length).contains(sounding),
              (0...(limit - length)).contains(tick),
              velocities.allSatisfy({ (0...127).contains($0.key) && (1...127).contains($0.value) }) else { return nil }
        let next = tick + length
        guard !velocities.isEmpty else {
            bars = max(bars, min(1024, meter.bar(at: next) + 1))
            return []
        }
        var track = current
        let end = tick + sounding
        guard track.canWriteStep(from: tick, to: end) else { return nil }
        track.prepareStep(in: tick..<end)
        guard !track.notes.contains(where: { note in
            velocities[note.pitch] != nil && note.startTick < end && tick < note.startTick + note.durationTicks
        }) else { return nil }
        let added = velocities.sorted { $0.key < $1.key }.map {
            MIDINote(pitch: $0.key, startTick: tick, durationTicks: sounding, velocity: $0.value)
        }
        track.notes = (track.notes + added).sorted { $0.startTick < $1.startTick }
        current = track
        bars = max(bars, min(1024, meter.bar(at: next) + 1))
        return Set(added.map(\.id))
    }

    /// A selected gated step can bridge its release gap. Without selection,
    /// only attacks ending exactly at the cursor qualify.
    mutating func tieStep(at tick: Int, length: Int, previousIDs: Set<UUID> = []) -> Set<UUID>? {
        let limit = meter.tick(atBar: 1024)
        guard (1...Self.maximumStepLength).contains(length), (1...(limit - length)).contains(tick) else { return nil }
        let end = tick + length
        var track = current
        track.prepareStep(in: (tick - 1)..<end)
        let targets = track.notes.filter { note in
            guard previousIDs.isEmpty || previousIDs.contains(note.id) else { return false }
            let distance = tick - note.startTick
            return note.durationTicks == distance || (!previousIDs.isEmpty &&
                MIDIStepRhythm.isGatedStep(advance: distance, duration: note.durationTicks))
        }
        let ids = Set(targets.map(\.id))
        guard !targets.isEmpty, previousIDs.isEmpty || ids == previousIDs,
              targets.allSatisfy({ track.canWriteStep(from: $0.startTick, to: end) }) else { return nil }
        var releases = [Int: Int]()
        for note in targets {
            guard releases[note.pitch] == nil else { return nil }
            releases[note.pitch] = note.startTick + note.durationTicks
        }
        for note in track.notes where !ids.contains(note.id) && note.startTick < end {
            if let release = releases[note.pitch], note.startTick + note.durationTicks > release { return nil }
        }
        var events = track.notes
        for i in events.indices where ids.contains(events[i].id) {
            events[i].durationTicks = end - events[i].startTick
        }
        track.notes = events
        current = track
        bars = max(bars, min(1024, meter.bar(at: end) + 1))
        return ids
    }
}

private extension MIDITrack {
    func canWriteStep(from start: Int, to end: Int) -> Bool {
        guard let layout = regionLayout else { return true }
        if let block = layout.first(where: { $0.ticks.contains(start) }) { return end <= block.endTick }
        return !layout.contains { $0.ticks.overlaps(start..<end) }
    }

    mutating func prepareStep(in range: Range<Int>) {
        for block in loopedRegions where (block.sourceEnd..<block.endTick).overlaps(range) {
            makeLoopEditable(block.id)
        }
    }
}
