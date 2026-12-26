import Foundation

struct ScoreEvent: Equatable, Sendable {
    // Tied fragments share the source ID. A rest has neither a pitch nor an ID.
    let id: UUID?
    let pitch: Int?
    let tick: Int
    let duration: Int
    let bass: Bool
    var accidental: String?
    let tiedFrom: Bool
    let tiedTo: Bool
    let muted: Bool

    private var value: ScoreValue { ScoreValue.nearest(duration) }
    var baseDuration: Int { value.base }
    var dotted: Bool { value.dotted }
    var triplet: Bool { value.triplet }
}

private struct ScoreValue {
    let base: Int
    let dotted: Bool
    let triplet: Bool
    var ticks: Int { dotted ? base * 3 / 2 : triplet ? base * 2 / 3 : base }

    static let values = [1920, 960, 480, 240, 120, 60, 30].flatMap { base in
        [ScoreValue(base: base, dotted: true, triplet: false),
         ScoreValue(base: base, dotted: false, triplet: false),
         ScoreValue(base: base, dotted: false, triplet: true)]
    }.sorted { $0.ticks > $1.ticks }

    private static let exact = Dictionary(uniqueKeysWithValues: values.map { ($0.ticks, $0) })
    private static let ordinary = values.filter { !$0.triplet }

    static func nearest(_ duration: Int) -> ScoreValue {
        // Only label a triplet when its duration matches exactly.
        exact[duration] ?? ordinary.min { abs($0.ticks - duration) < abs($1.ticks - duration) }!
    }

    // Decompose notatable lengths, but keep a humanized gate as one exact span
    // instead of adding a chain of tiny ties to account for timing deviations.
    static func segment(_ remaining: Int) -> Int {
        if remaining > 2880 { return 1920 }
        if remaining % 15 != 0 || remaining < 30 { return remaining }
        return ordinary.first {
            $0.ticks <= remaining && remaining - $0.ticks != 15
        }?.ticks ?? remaining
    }
}

struct ScoreMeasure {
    let events: [ScoreEvent]

    init(notes: [MIDINote], ticks: Range<Int>, meter: MIDIMeter, preferFlats: Bool) {
        guard !ticks.isEmpty else { events = []; return }
        let signature = meter.at(ticks.lowerBound)
        let compound = signature.numerator > 3 && signature.numerator.isMultiple(of: 3) && signature.denominator >= 8
        let beat = signature.beatTicks * (compound ? 3 : 1)
        var output = [ScoreEvent]()

        func append(_ note: MIDINote?, bass: Bool, from start: Int, to end: Int) {
            var cursor = start
            while cursor < end {
                var available = end - cursor
                let offset = (cursor - ticks.lowerBound) % beat
                // Complete a partial beat before writing the remaining rests.
                if note == nil && offset != 0 { available = min(available, beat - offset) }
                let length = ScoreValue.segment(available)
                output.append(ScoreEvent(id: note?.id, pitch: note?.pitch, tick: cursor,
                                         duration: length, bass: bass, accidental: nil,
                                         tiedFrom: note.map { cursor > $0.startTick } ?? false,
                                         tiedTo: note.map { cursor + length < $0.startTick + $0.durationTicks } ?? false,
                                         muted: note?.isMuted ?? false))
                cursor += length
            }
        }

        let visible = notes.filter {
            (0...127).contains($0.pitch) && $0.durationTicks > 0 &&
            $0.startTick < ticks.upperBound && $0.startTick + $0.durationTicks > ticks.lowerBound
        }.sorted { ($0.startTick, $0.pitch) < ($1.startTick, $1.pitch) }
        for bass in [false, true] {
            // Advance over the union of voices. A short chord tone ending
            // before another voice releases does not create a rest.
            var covered = ticks.lowerBound
            for note in visible where (note.pitch < 60) == bass {
                let start = max(note.startTick, ticks.lowerBound)
                let end = min(note.startTick + note.durationTicks, ticks.upperBound)
                if covered < start { append(nil, bass: bass, from: covered, to: start) }
                append(note, bass: bass, from: start, to: end)
                covered = max(covered, end)
            }
            if covered < ticks.upperBound { append(nil, bass: bass, from: covered, to: ticks.upperBound) }
        }
        output.sort { ($0.tick, $0.pitch ?? -1) < ($1.tick, $1.pitch ?? -1) }
        Self.spell(&output, preferFlats: preferFlats)
        events = output
    }

    private static func spell(_ events: inout [ScoreEvent], preferFlats: Bool) {
        // Natural pitch includes octave. A tie entering the bar neither repeats
        // its accidental nor establishes it for a new attack later in the bar.
        var state = [Int: Set<Bool>]()
        var start = 0
        while start < events.count {
            var end = start + 1
            while end < events.count && events[end].tick == events[start].tick { end += 1 }
            var chord = [Int: Set<Bool>]()
            var attacks = [(index: Int, natural: Int, altered: Bool)]()
            for i in start..<end where !events[i].tiedFrom {
                guard let pitch = events[i].pitch else { continue }
                let altered = [1, 3, 6, 8, 10].contains(pitch % 12)
                let natural = altered ? pitch + (preferFlats ? 1 : -1) : pitch
                if chord[natural, default: []].insert(altered).inserted {
                    attacks.append((i, natural, altered))
                }
            }
            for (index, natural, altered) in attacks {
                // Show both signs for a chromatic unison, then restate the
                // spelling on the next attack since the chord is ambiguous.
                if chord[natural]?.count == 2 || state[natural, default: [false]] != [altered] {
                    events[index].accidental = altered ? (preferFlats ? "♭" : "♯") : "♮"
                }
            }
            for (natural, signs) in chord { state[natural] = signs }
            start = end
        }
    }
}
