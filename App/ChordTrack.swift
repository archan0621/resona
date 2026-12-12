import Foundation

extension MIDIChord {
    private static func pitchClass(_ text: inout String) -> Int? {
        guard let first = text.first, let base = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][first.uppercased()] else { return nil }
        text.removeFirst()
        var pitch = base
        if let accidental = text.first, let delta = ["b": -1, "♭": -1, "♯": 1, "𝄪": 2, "𝄫": -2][String(accidental)] {
            pitch += delta
            text.removeFirst()
        }
        return (pitch + 12) % 12
    }

    init?(symbol: String) {
        var text = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "♯")
        guard let root = Self.pitchClass(&text) else { return nil }
        var bass = root
        if let slash = text.lastIndex(of: "/"), text[text.index(after: slash)...] != "9" {
            var suffix = String(text[text.index(after: slash)...])
            guard let pitch = Self.pitchClass(&suffix), suffix.isEmpty else { return nil }
            bass = pitch
            text = String(text[..<slash])
        }
        text = text.replacingOccurrences(of: "b", with: "♭")
        let aliases: [String: ChordQuality] = [
            "M": .major, "maj": .major, "M7": .major7, "M9": .major9, "Δ7": .major7,
            "-": .minor, "-7": .minor7, "°": .diminished, "°7": .diminished7,
            "ø7": .halfDiminished, "+": .augmented, "sus": .sus4
        ]
        guard let quality = aliases[text] ?? ChordQuality.allCases.first(where: {
            $0.symbol.lowercased() == text.lowercased() || $0.rawValue.lowercased() == text.lowercased()
        }) else { return nil }
        self.init(root: root, quality: quality, bass: bass)
    }

    var pitches: [Int] {
        let foundation = 48 + root
        var tones = quality.intervals.map { foundation + $0 }
        if bass != root {
            tones.removeAll { $0 % 12 == bass }
            tones.append(foundation - (root - bass + 12) % 12)
        }
        return tones.sorted()
    }
}

struct ChordBlock: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var chord: MIDIChord
    var startTick: Int
    var durationTicks: Int
    var endTick: Int { startTick + durationTicks }
    var ticks: Range<Int> { startTick..<endTick }

    static func valid(_ blocks: [Self], limit: Int) -> Bool {
        var end = 0
        var ids = Set<UUID>()
        for block in blocks {
            guard ids.insert(block.id).inserted, (0..<12).contains(block.chord.root),
                  (0..<12).contains(block.chord.bass), block.startTick >= end, block.startTick < limit,
                  block.durationTicks > 0, block.durationTicks <= limit - block.startTick else { return false }
            end = block.endTick
        }
        return true
    }

    static func progression(_ text: String, startingAt start: Int, length: Int) -> [Self]? {
        let symbols = text.split { $0.isWhitespace || $0 == "," || $0 == "|" }
        let limit = 1024 * MIDIComposition.ticksPerBar
        guard !symbols.isEmpty, (0..<limit).contains(start), length > 0,
              symbols.count <= (limit - start) / length else { return nil }
        var blocks = [Self]()
        for (i, token) in symbols.enumerated() {
            guard let chord = MIDIChord(symbol: String(token)) else { return nil }
            blocks.append(Self(chord: chord, startTick: start + i * length, durationTicks: length))
        }
        return blocks
    }

    /// Sweep note boundaries together so coincident releases and attacks never form transient chords.
    static func analyze(_ notes: [MIDINote], in range: Range<Int>) -> [Self] {
        var changes = [Int: [Int: Int]]()
        for note in notes {
            let start = max(range.lowerBound, note.startTick)
            let end = min(range.upperBound, note.startTick + note.durationTicks)
            guard start < end else { continue }
            changes[start, default: [:]][note.pitch, default: 0] += 1
            changes[end, default: [:]][note.pitch, default: 0] -= 1
        }
        var held = [Int: Int]()
        var result = [Self]()
        var previous = range.lowerBound
        for tick in changes.keys.sorted() {
            if previous < tick, let chord = MIDIChord.matches(held.keys).first {
                if let last = result.last, last.endTick == previous, last.chord == chord {
                    result[result.count - 1].durationTicks += tick - previous
                } else {
                    result.append(Self(chord: chord, startTick: previous, durationTicks: tick - previous))
                }
            }
            for (pitch, count) in changes[tick] ?? [:] {
                held[pitch, default: 0] += count
                if held[pitch] == 0 { held[pitch] = nil }
            }
            previous = tick
        }
        return result
    }

    func notes(offset: Int = 0) -> [MIDINote] {
        chord.pitches.map { MIDINote(pitch: $0, startTick: startTick - offset, durationTicks: durationTicks) }
    }
}

extension MIDIComposition {
    /// Replace only the written spans. Preserve rests and both sides of partially covered chords.
    @discardableResult
    mutating func writeChords(_ incoming: [ChordBlock], replacing id: UUID? = nil) -> Bool {
        let unit = Self.ticksPerBar
        guard let last = incoming.last, ChordBlock.valid(incoming, limit: 1024 * unit) else { return false }
        var kept = [ChordBlock]()
        var index = 0
        for original in chords where original.id != id {
            var cursor = original.startTick
            while index < incoming.count && incoming[index].endTick <= cursor { index += 1 }
            var j = index
            while j < incoming.count && incoming[j].startTick < original.endTick {
                let block = incoming[j]
                if cursor < block.startTick {
                    kept.append(ChordBlock(chord: original.chord, startTick: cursor, durationTicks: block.startTick - cursor))
                }
                cursor = max(cursor, block.endTick)
                j += 1
            }
            if cursor < original.endTick {
                var tail = original
                tail.startTick = cursor
                tail.durationTicks = original.endTick - cursor
                kept.append(tail)
            }
        }
        let next = (kept + incoming).sorted { $0.startTick < $1.startTick }
        guard ChordBlock.valid(next, limit: unit * 1024) else { return false }
        chords = next
        bars = max(bars, (last.endTick + unit - 1) / unit)
        return true
    }

    func analyzedChords(_ group: MIDIRegionGroup) -> [ChordBlock] {
        guard let excerpt = group.excerpt(in: self) else { return [] }
        let events = excerpt.tracks.filter { !$0.drums }.flatMap(\.notes)
        return ChordBlock.analyze(events, in: 0..<group.ticks.count).map {
            var block = $0
            block.startTick += group.ticks.lowerBound
            return block
        }
    }

    func chordInstrument(_ blocks: [ChordBlock], offset: Int = 0) -> MIDITrack {
        var track = MIDITrack(notes: blocks.flatMap { $0.notes(offset: offset) }, name: "Chords")
        if !current.drums {
            track.program = current.program
            track.variation = current.variation
        }
        if let first = blocks.first, let last = blocks.last {
            track.regionLayout = [MIDIRegion(startTick: first.startTick - offset,
                                             durationTicks: last.endTick - first.startTick)]
        }
        return track
    }
}

enum Accompaniment: String, Codable, CaseIterable, Sendable {
    case sustained = "Sustained"
    case pulse = "Quarter Notes"
    case broken = "Arpeggio"
    case bass = "Bass"

    func events(for blocks: [ChordBlock]) -> [MIDINote] {
        var result = [MIDINote]()
        for block in blocks {
            let tones = block.chord.pitches
            let beat = MIDIComposition.ticksPerBeat
            let step = switch self {
            case .sustained: block.durationTicks
            case .pulse: beat
            case .broken: beat / 2
            case .bass: beat * 2
            }
            for (i, tick) in stride(from: block.startTick, to: block.endTick, by: step).enumerated() {
                let pitches = switch self {
                case .sustained, .pulse: tones
                case .broken: [tones[i % tones.count]]
                case .bass: [36 + block.chord.bass]
                }
                let gate = self == .sustained ? step : step * 7 / 8
                let velocity = i == 0 ? 96 : (tick % beat == 0 ? 86 : 74)
                for pitch in pitches {
                    result.append(MIDINote(pitch: pitch, startTick: tick,
                                           durationTicks: min(gate, block.endTick - tick), velocity: velocity))
                }
            }
        }
        return result
    }
}

extension MIDITrack {
    mutating func follow(_ blocks: [ChordBlock], using pattern: Accompaniment) {
        guard !drums else { return }
        let regionID = regionLayout?.first?.id ?? UUID()
        regionLayout = nil
        regionBars = nil
        notes = pattern.events(for: blocks)
        if let first = blocks.first, let last = blocks.last {
            regionLayout = [MIDIRegion(id: regionID, startTick: first.startTick,
                                       durationTicks: last.endTick - first.startTick)]
        } else {
            regionLayout = []
        }
        accompaniment = pattern
    }

    func matchesAccompaniment(_ blocks: [ChordBlock]) -> Bool {
        guard let accompaniment else { return true }
        guard !drums else { return false }
        var expected = self
        expected.follow(blocks, using: accompaniment)
        return regionLayout == expected.regionLayout && notes.count == expected.notes.count &&
            zip(notes, expected.notes).allSatisfy {
                $0.pitch == $1.pitch && $0.startTick == $1.startTick &&
                $0.durationTicks == $1.durationTicks && $0.velocity == $1.velocity
            }
    }
}

extension MIDIComposition {
    mutating func addAccompaniment(_ pattern: Accompaniment) {
        var part = MIDITrack(name: pattern.rawValue)
        if pattern == .bass {
            part.program = 33
        } else if !current.drums {
            part.program = current.program
            part.variation = current.variation
        }
        part.solo = soloing
        part.follow(chords, using: pattern)
        tracks.append(part)
        active = tracks.count - 1
    }
}
