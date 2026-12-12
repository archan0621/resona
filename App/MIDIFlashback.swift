import Foundation

// Playback uses unwrapped sequencer ticks. At rest the first key starts a local clock.
struct MIDIFlashback {
    private var take = MIDITake(bars: 1024)
    private var origin: TimeInterval?
    private var lastEvent: TimeInterval?
    private var tempo = 120
    private var cycle: Range<Int>?
    private var cycleOffset = 0
    private var finished: Int?
    private var pedal = false

    var available: Bool { !take.notes.isEmpty }

    private func elapsed(_ now: TimeInterval) -> Int {
        Int((max(0, now - (origin ?? now)) * Double(tempo * MIDIComposition.ticksPerBeat) / 60).rounded())
    }

    mutating func receive(_ event: MIDITake.Event, now: TimeInterval, bpm: Int,
                          tick: Int?, cycle: Range<Int>?) {
        if case .pedal(let down) = event {
            // The keyboard also sends its current pedal state before each note.
            guard pedal != down else { return }
            pedal = down
        }
        let idle = tick == nil
        if case .press = event {
            if !available || finished != nil || idle != (origin != nil) ||
                (idle && now - (lastEvent ?? now) >= 20) || self.cycle != cycle {
                take = MIDITake(bars: 1024)
                origin = idle ? now : nil
                tempo = bpm
                self.cycle = cycle
                cycleOffset = 0
                if let cycle, let tick {
                    cycleOffset = (tick - cycle.lowerBound) / cycle.count * cycle.count
                }
                finished = nil
                if pedal { take.receive(.pedal(true), at: 0) }
            }
        }
        guard finished == nil, idle == (origin != nil) else { return }
        take.receive(event, at: tick.map { $0 - cycleOffset } ?? elapsed(now))
        lastEvent = now
    }

    mutating func finishPlayback(at tick: Int) {
        if origin == nil, finished == nil { finished = tick - cycleOffset }
    }

    func passes(now: TimeInterval, tick: Int?, playhead: Int, timed: Bool) -> [[MIDINote]] {
        let stop = origin == nil ? finished ?? ((tick ?? cycleOffset) - cycleOffset) : elapsed(now)
        let notes = take.snapshot(at: stop)
        guard available else { return [] }
        if origin != nil {
            return [notes.map { note in
                var copy = note
                copy.startTick = playhead + (timed ? note.startTick : 0)
                if !timed { copy.durationTicks = 1 }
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
    mutating func insertFlashback(_ passes: [[MIDINote]]) -> UUID? {
        guard !passes.isEmpty, tracks.count + passes.count < 65535 else { return nil }
        let unit = Self.ticksPerBar
        let source = current
        var additions = [MIDITrack]()
        var latest: UUID?
        for (index, notes) in passes.enumerated() {
            guard let start = notes.map(\.startTick).min(), start >= 0,
                  let end = notes.map({ $0.startTick + $0.durationTicks }).max(), end <= 1024 * unit else { return nil }
            let span = start..<end
            let reuse = passes.count == 1 && source.accompaniment == nil && source.canCreateRegion(ticks: span, limit: 1024)
            var part = source
            if !reuse {
                part.id = UUID()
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
