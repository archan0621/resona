import Foundation

// Playback uses unwrapped sequencer ticks. At rest, keep microseconds until the
// destination playhead and its tempo changes are known.
struct MIDIFlashback {
    private var take = MIDITake(endTick: 1024 * MIDIMeter.maxBarTicks)
    private var origin: TimeInterval?
    private var lastEvent: TimeInterval?
    private var tempo = 120
    private var cycle: Range<Int>?
    private var cycleOffset = 0
    private var finished: Int?
    private var pedal = false
    private var expression = [MIDIControlPoint.Kind: Int]()

    var available: Bool { !take.notes.isEmpty }

    private func elapsed(_ now: TimeInterval) -> Int {
        Int((max(0, now - (origin ?? now)) * 1_000_000).rounded())
    }

    private func destination(_ elapsed: Int, start: Int, map: MIDITempoMap) -> Int {
        let seconds = map.seconds(at: Double(start)) + Double(elapsed) / 1_000_000
        return Int(map.tick(at: seconds).rounded())
    }

    mutating func receive(_ event: MIDITake.Event, now: TimeInterval, bpm: Int,
                          tick: Int?, cycle: Range<Int>?) {
        if case .pedal(let down) = event {
            // The keyboard also sends its current pedal state before each note.
            guard pedal != down else { return }
            pedal = down
        }
        let idle = tick == nil
        if case let .control(kind, value) = event {
            let amount = min(kind.range.upperBound, max(kind.range.lowerBound, value))
            guard expression[kind, default: kind.neutral] != amount else { return }
            expression[kind] = amount
            // Wheel motion before the first key or between phrases sets the next initial state.
            guard available, finished == nil, idle == (origin != nil), self.cycle == cycle,
                  !idle || now - (lastEvent ?? now) < 20 else { return }
            take.receive(.control(kind, amount), at: tick.map { $0 - cycleOffset } ?? elapsed(now))
            return
        }
        if case .press = event {
            if !available || finished != nil || idle != (origin != nil) ||
                (idle && now - (lastEvent ?? now) >= 20) || self.cycle != cycle {
                take = MIDITake(endTick: idle ? Int.max : 1024 * MIDIMeter.maxBarTicks)
                origin = idle ? now : nil
                tempo = bpm
                self.cycle = cycle
                cycleOffset = 0
                if let cycle, let tick {
                    cycleOffset = (tick - cycle.lowerBound) / cycle.count * cycle.count
                }
                finished = nil
                if pedal { take.receive(.pedal(true), at: 0) }
                for (kind, value) in expression where value != kind.neutral {
                    take.receive(.control(kind, value), at: tick.map { $0 - cycleOffset } ?? 0)
                }
            }
        }
        guard finished == nil, idle == (origin != nil) else { return }
        take.receive(event, at: tick.map { $0 - cycleOffset } ?? elapsed(now))
        lastEvent = now
    }

    mutating func finishPlayback(at tick: Int) {
        if origin == nil, finished == nil { finished = tick - cycleOffset }
    }

    func recall(now: TimeInterval, tick: Int?, playhead: Int, timed: Bool,
                tempoMap: MIDITempoMap) -> (notes: [[MIDINote]], controls: [[MIDIControlPoint]]) {
        let notes = passes(now: now, tick: tick, playhead: playhead, timed: timed, tempoMap: tempoMap)
        return (notes, controlPasses(for: notes, tempoMap: tempoMap, timed: timed))
    }

    // A note ID survives rebasing and unambiguously identifies its unwrapped cycle,
    // even when empty passes between two performances have been discarded.
    func controlPasses(for passes: [[MIDINote]], tempoMap: MIDITempoMap? = nil,
                       timed: Bool = true) -> [[MIDIControlPoint]] {
        if origin != nil {
            let map = tempoMap ?? MIDITempoMap(bpm: tempo, events: [])
            return passes.map { notes in
                guard let start = notes.map(\.startTick).min(),
                      let end = notes.map({ $0.startTick + $0.durationTicks }).max() else { return [] }
                let points = take.controls.compactMap { point -> MIDIControlPoint? in
                    guard timed || point.tick == 0 else { return nil }
                    let tick = destination(point.tick, start: start, map: map)
                    guard tick < end else { return nil }
                    return MIDIControlPoint(tick: tick, kind: point.kind, value: point.value)
                }
                return MIDIControlPoint.ordered(points)
            }
        }
        let starts = Dictionary(uniqueKeysWithValues: take.notes.map { ($0.id, $0.startTick) })
        let points = MIDIControlPoint.ordered(take.controls)
        return passes.map { notes in
            guard let first = notes.compactMap({ starts[$0.id] }).min(),
                  let start = notes.map(\.startTick).min(),
                  let end = notes.map({ $0.startTick + $0.durationTicks }).max(), end > start else { return [] }
            let span = first..<(first + (end - start))
            return MIDIControlPoint.clip(points, to: span).map {
                MIDIControlPoint(tick: start + $0.tick, kind: $0.kind, value: $0.value)
            }
        }
    }

    func passes(now: TimeInterval, tick: Int?, playhead: Int, timed: Bool,
                tempoMap: MIDITempoMap? = nil) -> [[MIDINote]] {
        let stop = origin == nil ? finished ?? ((tick ?? cycleOffset) - cycleOffset) : elapsed(now)
        let notes = take.snapshot(at: stop)
        guard available else { return [] }
        if origin != nil {
            let map = tempoMap ?? MIDITempoMap(bpm: tempo, events: [])
            return [notes.map { note in
                var copy = note
                copy.startTick = timed ? destination(note.startTick, start: playhead, map: map) : playhead
                let end = timed ? destination(note.startTick + note.durationTicks, start: playhead, map: map) : playhead
                copy.durationTicks = max(1, end - copy.startTick)
                return copy
            }]
        }
        guard let cycle else { return [notes] }
        var passes = [Int: [MIDINote]]()
        for note in notes {
            let pass = (note.startTick - cycle.lowerBound) / cycle.count
            var copy = note
            copy.startTick -= pass * cycle.count
            copy.durationTicks = min(copy.durationTicks, cycle.upperBound - copy.startTick)
            passes[pass, default: []].append(copy)
        }
        return passes.keys.sorted().compactMap { passes[$0] }
    }
}

extension MIDIComposition {
    // Keep existing regions intact. Earlier loop passes are muted alternate tracks.
    mutating func insertFlashback(_ passes: [[MIDINote]], controls: [[MIDIControlPoint]] = []) -> UUID? {
        guard !passes.isEmpty, tracks.count + passes.count < 65535,
              controls.isEmpty || controls.count == passes.count else { return nil }
        let limit = meter.tick(atBar: 1024)
        let source = current
        var additions = [MIDITrack]()
        var latest: UUID?
        for (index, notes) in passes.enumerated() {
            guard let start = notes.map(\.startTick).min(), start >= 0,
                  let end = notes.map({ $0.startTick + $0.durationTicks }).max(), end <= limit else { return nil }
            let span = start..<end
            let reuse = passes.count == 1 && source.accompaniment == nil && source.canCreateRegion(ticks: span, limit: 1024)
            var part = source
            if !reuse {
                part.id = UUID()
                part.controls = []
                part.sourceChannel = nil
                part.accompaniment = nil
                part.performance = nil
                part.regionLayout = []
                part.regionBars = nil
                part.notes = []
                part.rename(source.title + " · Take \(index + 1)")
                part.muted = index != passes.count - 1
                if part.muted { part.solo = false }
            }
            guard let id = part.createRegion(ticks: span, limit: 1024) else { return nil }
            let points = controls.isEmpty ? [] : controls[index]
            guard points.allSatisfy({ span.contains($0.tick) && $0.kind.range.contains($0.value) }) else { return nil }
            let block = MIDIRegion(id: id, startTick: start, durationTicks: span.count)
            part.placeControls([MIDIRegionControls(block, playback: MIDIControlPoint.ordered(points))], delta: 0)
            part.notes += notes
            latest = id
            additions.append(part)
        }
        if additions.first?.id == source.id {
            current = additions[0]
        } else {
            tracks.insert(contentsOf: additions, at: active + 1)
            active += additions.count
        }
        bars = max(bars, additions.map(\.minimumBars).max() ?? 1)
        return latest
    }
}
