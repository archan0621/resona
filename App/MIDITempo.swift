import Foundation

/// Describes the transition into a tempo point. A missing curve holds the previous tempo.
struct MIDITempoCurve: Codable, Hashable, Sendable {
    static let divisions = [1, 2, 4, 8, 16, 32, 64, 128]
    var bend: Double = 0
    var division: Int = 64

    var isValid: Bool { (-1...1).contains(bend) && Self.divisions.contains(division) }

    // Quadratic Bézier with a midpoint control. Positive bends reach the target earlier.
    func fraction(_ u: Double) -> Double {
        u + bend * u * (1 - u)
    }
}

/// Store the exact MIDI duration of a quarter note. BPM is the rounded editor value.
struct MIDITempoPoint: Codable, Hashable, Sendable {
    var tick: Int
    var microseconds: Int
    var curve: MIDITempoCurve?

    init(tick: Int, microseconds: Int, curve: MIDITempoCurve? = nil) {
        self.tick = tick
        self.microseconds = microseconds
        self.curve = curve
    }

    init(tick: Int, bpm: Int, curve: MIDITempoCurve? = nil) {
        self.init(tick: tick, microseconds: bpm > 0 ? (60_000_000 + bpm / 2) / bpm : 0, curve: curve)
    }

    var bpm: Int { microseconds > 0 ? (60_000_000 + microseconds / 2) / microseconds : 0 }
    var isSupported: Bool { (60_060...15_000_000).contains(microseconds) }
    var isCanonical: Bool { microseconds == Self(tick: tick, bpm: bpm).microseconds }
    var exactBPM: Double { isCanonical ? Double(bpm) : 60_000_000 / Double(microseconds) }
    fileprivate var secondsPerTick: Double {
        let quarter = isCanonical ? 60 / Double(bpm) : Double(microseconds) / 1_000_000
        return quarter / Double(MIDIComposition.ticksPerBeat)
    }

    static func valid(_ events: [Self], bpm: Int, limit: Int) -> Bool {
        guard (4...999).contains(bpm) else { return false }
        var previous = -1
        for point in events {
            guard point.tick > previous, point.tick < limit, point.isSupported,
                  point.curve?.isValid != false else { return false }
            if point.tick == 0 && (point.bpm != bpm || point.isCanonical || point.curve != nil) { return false }
            previous = point.tick
        }
        return true
    }
}

struct MIDITempoMap: Hashable, Sendable {
    private struct Segment: Hashable, Sendable {
        let tick: Int
        let microseconds: Int
        let seconds: Double
        let secondsPerTick: Double

        init(_ point: MIDITempoPoint, after previous: Segment? = nil) {
            tick = point.tick
            microseconds = point.microseconds
            secondsPerTick = point.secondsPerTick
            if let previous {
                seconds = previous.seconds + Double(tick - previous.tick) * previous.secondsPerTick
            } else {
                seconds = 0
            }
        }
    }
    private let segments: [Segment]

    init(bpm: Int, events: [MIDITempoPoint]) {
        var anchor = MIDITempoPoint(tick: 0, bpm: bpm)
        if let first = events.first, first.tick == 0 { anchor = first }
        var result = [Segment(anchor)]
        result.reserveCapacity(events.count + 1)
        // The same sampled clock drives MIDI files, offline audio and the live transport.
        // Keep the authored endpoints even when two neighboring tempos are identical.
        for point in events where point.tick > anchor.tick {
            if let curve = point.curve, curve.isValid, anchor.isSupported, point.isSupported,
               point.tick <= 1024 * MIDIMeter.maxBarTicks, point.microseconds != anchor.microseconds {
                let step = MIDIComposition.ticksPerBar / curve.division
                let span = point.tick - anchor.tick
                let initial = anchor.exactBPM
                let delta = point.exactBPM - initial
                for offset in stride(from: step, to: span, by: step) {
                    let fraction = curve.fraction(Double(offset) / Double(span))
                    let duration = Int((60_000_000 / (initial + delta * fraction)).rounded())
                    guard duration != result.last?.microseconds else { continue }
                    let sample = MIDITempoPoint(tick: anchor.tick + offset, microseconds: duration)
                    result.append(Segment(sample, after: result.last))
                }
            }
            result.append(Segment(point, after: result.last))
            anchor = point
        }
        segments = result
    }

    // Segment zero extends backwards through the count-in.
    private func index(where started: (Segment) -> Bool) -> Int {
        var low = 0
        var high = segments.count
        while high - low > 1 {
            let mid = (low + high) / 2
            if started(segments[mid]) { low = mid } else { high = mid }
        }
        return low
    }

    func bpm(at tick: Int) -> Int {
        MIDITempoPoint(tick: tick, microseconds: microseconds(at: tick)).bpm
    }

    func microseconds(at tick: Int) -> Int { segments[index { $0.tick <= tick }].microseconds }

    // The caller emits the effective opening tempo separately, including for partial ramps.
    func changes(in range: Range<Int>) -> [MIDITempoPoint] {
        guard !range.isEmpty else { return [] }
        let first = index { $0.tick <= range.lowerBound } + 1
        let end = index { $0.tick < range.upperBound } + 1
        return segments[first..<end].map {
            MIDITempoPoint(tick: $0.tick - range.lowerBound, microseconds: $0.microseconds)
        }
    }

    func seconds(at tick: Double) -> Double {
        let start = segments[index { Double($0.tick) <= tick }]
        let delta = tick - Double(start.tick)
        return start.seconds + delta * start.secondsPerTick
    }

    func tick(at seconds: Double) -> Double {
        let start = segments[index { $0.seconds <= seconds }]
        let delta = seconds - start.seconds
        return Double(start.tick) + delta / start.secondsPerTick
    }
}

extension MIDIComposition {
    func tempoIndex(after tick: Int) -> Int {
        var low = 0
        var high = tempoEvents.count
        while low < high {
            let mid = (low + high) / 2
            if tempoEvents[mid].tick <= tick { low = mid + 1 } else { high = mid }
        }
        return low
    }

    mutating func copyTempo(from song: MIDIComposition, in range: Range<Int>) {
        let opening = MIDITempoPoint(tick: 0, microseconds: song.tempoMap.microseconds(at: range.lowerBound))
        bpm = opening.bpm
        var events = opening.isCanonical ? [] : [opening]
        events.append(contentsOf: song.tempoMap.changes(in: range))
        tempoEvents = events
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
