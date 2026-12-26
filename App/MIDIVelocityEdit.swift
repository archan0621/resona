import Foundation

struct VelocityPoint: Equatable {
    var tick: Int
    var velocity: Int

    init(tick: Int, velocity: Int) {
        self.tick = tick
        self.velocity = min(127, max(1, velocity))
    }
}

extension MIDITrack {
    mutating func drawVelocity(from start: VelocityPoint, to end: VelocityPoint,
                               tolerance: Int, selection: Set<UUID>?, baseline: [UUID: Int]? = nil) {
        let first = min(start.tick, end.tick) - tolerance
        let last = max(start.tick, end.tick) + tolerance
        let delta = end.tick - start.tick
        var changed = false
        var result = notes
        for i in notes.indices {
            let note = notes[i]
            guard selection?.contains(note.id) != false else { continue }
            guard (first...last).contains(note.startTick) else {
                if let initial = baseline?[note.id], note.velocity != initial {
                    result[i].velocity = initial
                    changed = true
                }
                continue
            }
            let progress = delta == 0 ? 1 : min(1, max(0, Double(note.startTick - start.tick) / Double(delta)))
            let velocity = start.velocity + Int((Double(end.velocity - start.velocity) * progress).rounded())
            if note.velocity != velocity {
                result[i].velocity = velocity
                changed = true
            }
        }
        if changed { notes = result }
    }
}

// Resolve track and note ownership once at the start of a gesture. A straight
// ramp is recomputed from the initial notes when the pointer reverses direction.
struct MIDIVelocityEdit {
    private struct Lane {
        let source: MIDITrack
        let initial: [UUID: Int]
        let ids: Set<UUID>

        func restoreLinkIfUnchanged(_ part: inout MIDITrack) {
            guard source.accompaniment != nil, part.accompaniment == nil,
                  part.notes == source.notes, part.regionLayout == source.regionLayout,
                  part.drums == source.drums, part.program == source.program,
                  part.variation == source.variation, part.customPatch == source.customPatch else { return }
            part.accompaniment = source.accompaniment
            part.performance = source.performance
        }
    }

    private let lanes: [Lane]
    let anchor: MIDINote
    let range: ClosedRange<Int>

    init?(_ song: MIDIComposition, scope: RollScope, selection: Set<UUID>?, anchor id: UUID? = nil) {
        var lanes = [Lane]()
        var anchor: MIDINote?
        var low = 127
        var high = 1
        for layer in scope.layers(in: song).reversed() {
            var initial = [UUID: Int]()
            for note in layer.notes where selection?.contains(note.id) != false {
                if anchor == nil && (id == nil || id == note.id) { anchor = note }
                low = min(low, note.velocity)
                high = max(high, note.velocity)
                initial[note.id] = note.velocity
            }
            if !initial.isEmpty { lanes.append(Lane(source: song.tracks[layer.index], initial: initial, ids: Set(initial.keys))) }
        }
        guard let anchor else { return nil }
        self.anchor = anchor
        self.lanes = lanes
        range = low...high
    }

    func adjust(_ song: inout MIDIComposition, to value: Int, equal: Bool) {
        let target = min(127, max(1, value))
        let delta = target - anchor.velocity
        for lane in lanes {
            guard let index = song.tracks.firstIndex(where: { $0.id == lane.source.id }) else { continue }
            var part = song.tracks[index]
            var notes = part.notes
            for i in notes.indices {
                guard let initial = lane.initial[notes[i].id] else { continue }
                notes[i].velocity = equal ? target : min(127, max(1, initial + delta))
            }
            if notes != part.notes { part.notes = notes }
            lane.restoreLinkIfUnchanged(&part)
            if part != song.tracks[index] { song.tracks[index] = part }
        }
    }

    func draw(_ song: inout MIDIComposition, from start: VelocityPoint, to end: VelocityPoint,
              tolerance: Int, ramp: Bool) {
        for lane in lanes {
            guard let index = song.tracks.firstIndex(where: { $0.id == lane.source.id }) else { continue }
            var part = song.tracks[index]
            part.drawVelocity(from: start, to: end, tolerance: tolerance, selection: lane.ids,
                              baseline: ramp ? lane.initial : nil)
            lane.restoreLinkIfUnchanged(&part)
            if part != song.tracks[index] { song.tracks[index] = part }
        }
    }
}
