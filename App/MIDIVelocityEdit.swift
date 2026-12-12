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
                               tolerance: Int, selection: Set<UUID>?) {
        let first = min(start.tick, end.tick) - tolerance
        let last = max(start.tick, end.tick) + tolerance
        let delta = end.tick - start.tick
        var changed = false
        var result = notes
        for i in notes.indices {
            let note = notes[i]
            guard (first...last).contains(note.startTick),
                  selection?.contains(note.id) != false else { continue }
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
        let ids: Set<UUID>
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
            var ids = Set<UUID>()
            for note in layer.notes where selection?.contains(note.id) != false {
                if anchor == nil && (id == nil || id == note.id) { anchor = note }
                low = min(low, note.velocity)
                high = max(high, note.velocity)
                ids.insert(note.id)
            }
            if !ids.isEmpty { lanes.append(Lane(source: song.tracks[layer.index], ids: ids)) }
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
            var part = lane.source
            var notes = part.notes
            for i in notes.indices where lane.ids.contains(notes[i].id) {
                notes[i].velocity = equal ? target : min(127, max(1, notes[i].velocity + delta))
            }
            if notes != part.notes { part.notes = notes }
            if part != song.tracks[index] { song.tracks[index] = part }
        }
    }

    func draw(_ song: inout MIDIComposition, from start: VelocityPoint, to end: VelocityPoint,
              tolerance: Int, ramp: Bool) {
        for lane in lanes {
            guard let index = song.tracks.firstIndex(where: { $0.id == lane.source.id }) else { continue }
            var part = ramp ? lane.source : song.tracks[index]
            part.drawVelocity(from: start, to: end, tolerance: tolerance, selection: lane.ids)
            if part != song.tracks[index] { song.tracks[index] = part }
        }
    }
}
