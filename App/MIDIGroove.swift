import Foundation

/// One bar of phrasing, indexed from each downbeat. Unplayed slots stay untouched.
struct MIDIGroove: Codable, Equatable {
    struct Pulse: Codable, Equatable {
        let offset: Int
        let velocity: Int
    }
    let step: Int
    let pulses: [Int: Pulse]

    private static func slot(_ tick: Int, step: Int, meter: MIDIMeter) -> (index: Int, grid: Int) {
        let bar = meter.range(ofBar: meter.bar(at: tick))
        let index = (tick - bar.lowerBound + step / 2) / step
        let grid = bar.lowerBound + index * step
        if grid >= bar.upperBound { return (0, bar.upperBound) }
        return (index, grid)
    }

    init?(song: MIDIComposition, selection: QuantizeSelection, step: Int) {
        guard [120, 240].contains(step) else { return nil }
        var groups = [Int: [Pulse]]()
        for track in song.tracks {
            if selection.notes.isEmpty && selection.regions.isEmpty && track.id != song.current.id { continue }
            let notes = selection.notes.isEmpty
                ? track.noteScope(time: selection.time, regions: selection.regions)
                : track.notes.filter { selection.notes.contains($0.id) }
            for note in notes where !note.isMuted {
                let slot = Self.slot(note.startTick, step: step, meter: song.meter)
                groups[slot.index, default: []].append(Pulse(offset: note.startTick - slot.grid, velocity: note.velocity))
            }
        }
        guard !groups.isEmpty else { return nil }
        self.step = step
        pulses = groups.mapValues { group in
            func median(_ values: [Int]) -> Int {
                let sorted = values.sorted()
                return (sorted[(values.count - 1) / 2] + sorted[values.count / 2]) / 2
            }
            return Pulse(offset: median(group.map(\.offset)), velocity: median(group.map(\.velocity)))
        }
    }

    static func read(_ data: Data) -> Self? {
        guard let groove = try? JSONDecoder().decode(Self.self, from: data),
              [120, 240].contains(groove.step), !groove.pulses.isEmpty,
              groove.pulses.allSatisfy({ $0.key >= 0 && (-groove.step/2...groove.step/2).contains($0.value.offset)
                  && (1...127).contains($0.value.velocity) }) else { return nil }
        return groove
    }

    func apply(_ note: MIDINote, meter: MIDIMeter, bounds: ClosedRange<Int>, strength: Int, dynamics: Bool) -> MIDINote {
        let source = note.originalTick ?? note.startTick
        guard bounds.contains(source) else { return note }
        let slot = Self.slot(source, step: step, meter: meter)
        guard let pulse = pulses[slot.index] else { return note }
        let amount = Double(min(100, max(0, strength))) / 100
        let target = source + Int((Double(slot.grid + pulse.offset - source) * amount).rounded())
        var result = note
        result.startTick = min(bounds.upperBound, max(bounds.lowerBound, target))
        result.originalTick = result.startTick == source ? nil : source
        if dynamics { result.velocity = pulse.velocity }
        return result
    }
}
