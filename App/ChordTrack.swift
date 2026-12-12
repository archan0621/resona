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

    static func progression(_ text: String, startingAt start: Int, length: Int, meter: MIDIMeter = .common) -> [Self]? {
        let symbols = text.split { $0.isWhitespace || $0 == "," || $0 == "|" }
        let limit = 1024 * meter.barTicks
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
        let unit = meter.barTicks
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
        track.meter = meter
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
}

struct PlayingStyle: Codable, Equatable, Sendable {
    enum Complexity: String, Codable, CaseIterable, Sendable {
        case simple = "Low", normal = "Mid", busy = "High"
    }
    var pattern: Accompaniment
    var intensity = 50
    var complexity = Complexity.normal

    func append(_ chord: MIDIChord, in span: Range<Int>, to events: inout [MIDINote]) {
        let tones = chord.pitches
        // Pattern lengths are note values. Changing the bar grid preserves their timing.
        let quarter = MIDIComposition.ticksPerBeat
        let step: Int
        switch pattern {
        case .sustained: step = complexity == .busy ? quarter * 2 : span.count
        case .pulse: step = quarter
        case .broken: step = quarter / 2
        case .bass: step = quarter * 2
        }
        let spacing = pattern == .sustained ? step :
            (complexity == .simple ? step * 2 : complexity == .busy ? step / 2 : step)
        for (i, tick) in stride(from: span.lowerBound, to: span.upperBound, by: spacing).enumerated() {
            let pitches: [Int]
            switch pattern {
            case .sustained:
                pitches = complexity == .simple ? [tones[0], tones[tones.count - 1]] : tones
            case .pulse:
                pitches = tones
            case .broken:
                let index = i % (2 * tones.count - 2)
                pitches = [complexity == .busy ? tones[min(index, 2 * tones.count - 2 - index)] : tones[i % tones.count]]
            case .bass:
                let bass = 36 + chord.bass
                pitches = [complexity == .busy && i % 2 == 1 ? bass + 12 : bass]
            }
            let gate = pattern == .sustained ? spacing : spacing * 7 / 8
            let accent = i == 0 ? 96 : (tick % quarter == 0 ? 86 : 74)
            let velocity = min(127, max(1, accent + intensity - 50))
            for pitch in pitches {
                events.append(MIDINote(pitch: pitch, startTick: tick,
                                       durationTicks: min(gate, span.upperBound - tick), velocity: velocity))
            }
        }
    }
}

struct PerformanceMap: Codable, Equatable, Sendable {
    struct Section: Codable, Equatable, Sendable {
        var ticks: Range<Int>
        var style: PlayingStyle
    }
    var base: PlayingStyle
    var sections: [Section] = []

    func valid(limit: Int) -> Bool {
        var end = 0
        guard (0...100).contains(base.intensity) else { return false }
        for section in sections {
            guard section.ticks.lowerBound >= end, !section.ticks.isEmpty,
                  section.ticks.upperBound <= limit, (0...100).contains(section.style.intensity) else { return false }
            end = section.ticks.upperBound
        }
        return true
    }

    func style(at tick: Int?) -> PlayingStyle {
        guard let tick else { return base }
        return sections.first { $0.ticks.contains(tick) }?.style ?? base
    }

    // Change one parameter across a selection without flattening its other variations.
    mutating func edit(_ span: Range<Int>?, change: (inout PlayingStyle) -> Void) {
        guard let span else { change(&base); return }
        var cursor = span.lowerBound
        var edits = [Section]()
        for section in sections where section.ticks.overlaps(span) {
            let overlap = section.ticks.clamped(to: span)
            if cursor < overlap.lowerBound {
                edits.append(Section(ticks: cursor..<overlap.lowerBound, style: base))
            }
            edits.append(Section(ticks: overlap, style: section.style))
            cursor = overlap.upperBound
        }
        if cursor < span.upperBound { edits.append(Section(ticks: cursor..<span.upperBound, style: base)) }
        for index in edits.indices { change(&edits[index].style) }
        replace(span, with: edits)
    }

    mutating func set(_ style: PlayingStyle?, in span: Range<Int>) {
        replace(span, with: style.map { [Section(ticks: span, style: $0)] } ?? [])
    }

    private mutating func replace(_ span: Range<Int>, with edits: [Section]) {
        guard !span.isEmpty else { return }
        var pieces = [Section]()
        for section in sections {
            guard section.ticks.overlaps(span) else { pieces.append(section); continue }
            if section.ticks.lowerBound < span.lowerBound {
                pieces.append(Section(ticks: section.ticks.lowerBound..<span.lowerBound, style: section.style))
            }
            if section.ticks.upperBound > span.upperBound {
                pieces.append(Section(ticks: span.upperBound..<section.ticks.upperBound, style: section.style))
            }
        }
        pieces.append(contentsOf: edits)
        sections.removeAll()
        for piece in pieces.sorted(by: { $0.ticks.lowerBound < $1.ticks.lowerBound }) {
            if let last = sections.last, last.style == piece.style, last.ticks.upperBound == piece.ticks.lowerBound {
                sections[sections.count - 1].ticks = last.ticks.lowerBound..<piece.ticks.upperBound
            } else { sections.append(piece) }
        }
    }

    func events(for blocks: [ChordBlock]) -> [MIDINote] {
        var result = [MIDINote]()
        var index = 0
        for block in blocks {
            var cursor = block.startTick
            while cursor < block.endTick {
                while index < sections.count && sections[index].ticks.upperBound <= cursor { index += 1 }
                var style = base
                var end = block.endTick
                if index < sections.count {
                    let section = sections[index]
                    if section.ticks.contains(cursor) {
                        style = section.style
                        end = min(end, section.ticks.upperBound)
                    } else { end = min(end, section.ticks.lowerBound) }
                }
                style.append(block.chord, in: cursor..<end, to: &result)
                cursor = end
            }
        }
        return result
    }
}

extension MIDITrack {
    var playingMap: PerformanceMap? {
        accompaniment.map { performance ?? PerformanceMap(base: PlayingStyle(pattern: $0)) }
    }

    mutating func perform(_ map: PerformanceMap, over blocks: [ChordBlock]) {
        guard !drums, map.valid(limit: 1024 * meter.barTicks) else { return }
        let regionID = regionLayout?.first?.id ?? UUID()
        let mutedRegion = regionLayout?.first?.isMuted == true
        // Generated notes receive new identities. Keep mutes on unchanged
        // attacks when the user edits another chord or switches playing style.
        let mutedAttacks = Dictionary(grouping: notes.filter(\.isMuted), by: \.startTick)
        regionLayout = nil
        regionBars = nil
        notes = map.events(for: blocks).map { event in
            var note = event
            note.isMuted = mutedAttacks[event.startTick]?.contains { $0.pitch == event.pitch } == true
            return note
        }
        if let first = blocks.first, let last = blocks.last {
            regionLayout = [MIDIRegion(id: regionID, startTick: first.startTick,
                                       durationTicks: last.endTick - first.startTick)]
            regionLayout?[0].isMuted = mutedRegion
        } else {
            regionLayout = []
        }
        accompaniment = map.base.pattern
        performance = map.sections.isEmpty && map.base == PlayingStyle(pattern: map.base.pattern) ? nil : map
    }

    mutating func follow(_ blocks: [ChordBlock], using pattern: Accompaniment) {
        var map = playingMap ?? PerformanceMap(base: PlayingStyle(pattern: pattern))
        map.base.pattern = pattern
        perform(map, over: blocks)
    }

    func matchesAccompaniment(_ blocks: [ChordBlock]) -> Bool {
        guard let accompaniment else { return performance == nil }
        if let performance, performance.base.pattern != accompaniment { return false }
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
        part.meter = meter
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

private extension MIDITempoCurve {
    /// Restrict the quadratic to either side of the split and normalize each
    /// piece to its own endpoints. The two pieces retain the original slope.
    func split(at u: Double) -> (left: Self, right: Self) {
        let left = bend * u / (1 + bend * (1 - u))
        let right = bend * (1 - u) / (1 - bend * u)
        return (Self(bend: min(1, max(-1, left)), division: division),
                Self(bend: min(1, max(-1, right)), division: division))
    }
}

extension MIDIComposition {
    /// Each destination owns the transition from the preceding point.
    @discardableResult
    mutating func setTempoCurve(_ curve: MIDITempoCurve?, at tick: Int) -> Bool {
        guard tick > 0, tick < endTick, curve?.isValid != false,
              let index = tempoEvents.firstIndex(where: { $0.tick == tick }) else { return false }
        var next = self
        next.tempoEvents[index].curve = curve
        return commitTempo(next)
    }

    @discardableResult
    mutating func setTempo(_ value: Int?, at tick: Int) -> Bool {
        updateTempo(value, at: tick, replacing: tick)
    }

    @discardableResult
    mutating func insertTempoPoint(at tick: Int) -> Bool {
        guard tick > 0, tick < endTick else { return false }
        let point = MIDITempoPoint(tick: tick, microseconds: tempoMap.microseconds(at: tick))
        var next = self
        guard next.placeTempoPoint(point, splittingCurve: true) else { return false }
        return commitTempo(next)
    }

    @discardableResult
    mutating func moveTempo(from source: Int, to tick: Int, bpm value: Int) -> Bool {
        guard source == 0 ? tick == 0 : (tick > 0 && tempoEvents.contains { $0.tick == source }) else { return false }
        return updateTempo(value, at: tick, replacing: source)
    }

    @discardableResult
    mutating func copyTempoPoint(from source: Int, to tick: Int) -> Bool {
        guard tick > 0, tick != source else { return false }
        let original = tempoEvents.first { $0.tick == source }
        guard source == 0 || original != nil else { return false }
        return updateTempo(original?.bpm ?? bpm, at: tick, replacing: source, copy: true)
    }

    private mutating func updateTempo(_ value: Int?, at tick: Int, replacing source: Int, copy: Bool = false) -> Bool {
        guard (0..<endTick).contains(tick), value.map({ (4...999).contains($0) }) ?? true else { return false }
        var next = self
        if tick == 0 {
            guard let value else { return false }
            if value == bpm { return true }
            next.bpm = value
        } else {
            let index = tempoEvents.firstIndex { $0.tick == source }
            guard index != nil || (copy && source == 0) || (source == tick && value != nil) else { return false }
            let original = index.map { tempoEvents[$0] }
            if let index, !copy { next.tempoEvents.remove(at: index) }
            if let value {
                var point = MIDITempoPoint(tick: tick, bpm: value, curve: original?.curve)
                // Horizontal drags must preserve the file's exact microseconds per quarter.
                if let original, original.bpm == value { point.microseconds = original.microseconds }
                guard next.placeTempoPoint(point, splittingCurve: original == nil && !copy) else { return false }
            }
        }
        return commitTempo(next)
    }

    private mutating func placeTempoPoint(_ inserted: MIDITempoPoint, splittingCurve: Bool) -> Bool {
        let index = tempoEvents.firstIndex { $0.tick >= inserted.tick } ?? tempoEvents.count
        var point = inserted
        if index < tempoEvents.count {
            let destination = tempoEvents[index]
            guard destination.tick != inserted.tick else { return false }
            if splittingCurve, let curve = destination.curve {
                let start = index > 0 ? tempoEvents[index - 1].tick : 0
                let u = Double(inserted.tick - start) / Double(destination.tick - start)
                let halves = curve.split(at: u)
                point.curve = halves.left
                tempoEvents[index].curve = halves.right
            }
        }
        tempoEvents.insert(point, at: index)
        return true
    }

    mutating func commitTempo(_ proposed: MIDIComposition) -> Bool {
        var next = proposed
        guard MIDITempoPoint.valid(next.tempoEvents, bpm: next.bpm, limit: next.endTick) else { return false }
        if !next.stems.isEmpty {
            let required = next.requiredBars(at: next.bpm)
            guard required <= 1024 else { return false }
            next.bars = max(next.bars, required)
        }
        self = next
        return true
    }
}
