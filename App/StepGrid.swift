import Foundation

enum StepGrid {
    /// A cell owns attacks at one pitch and tick, not notes sustaining through it.
    /// Clearing or adjusting a cell therefore leaves off-grid performances intact.
    static func apply(to song: inout MIDIComposition, pitch: Int, tick: Int, length: Int, velocity: Int?) {
        guard song.tracks.indices.contains(song.active), (0...127).contains(pitch),
              (0..<song.endTick).contains(tick) else { return }
        if let velocity, !(1...127).contains(velocity) { return }

        var track = song.current
        let loop = track.loopedRegions.first { $0.ticks.contains(tick) }
        let source = loop.map { $0.startTick + (tick - $0.startTick) % $0.sourceLength } ?? tick
        let hits = track.notes.filter { $0.pitch == pitch && $0.startTick == source }
        if hits.isEmpty {
            guard velocity != nil, length > 0 else { return }
        } else if let velocity, hits.allSatisfy({ $0.velocity == velocity }) {
            return
        }

        // As in the piano roll, source edits stay linked. Editing a repeated
        // pass materializes that loop only after confirming a real change.
        if let loop, tick >= loop.sourceEnd {
            guard song.hasSafeLoopExpansion else { return }
            track.makeLoopEditable(loop.id)
        }
        var notes = track.notes
        if let velocity, hits.isEmpty {
            var end = tick + min(length, song.endTick - tick)
            if let loop {
                end = min(end, loop.endTick, tick + loop.sourceEnd - source)
            } else if let next = track.regionLayout?.first(where: { $0.startTick > tick }) {
                end = min(end, next.startTick)
            }
            // Do not extend the new gate through a later attack on the same key.
            for note in notes where note.pitch == pitch && note.startTick > tick {
                end = min(end, note.startTick)
            }
            let note = MIDINote(pitch: pitch, startTick: tick, durationTicks: end - tick, velocity: velocity)
            let index = notes.firstIndex { $0.startTick > tick } ?? notes.endIndex
            notes.insert(note, at: index)
        } else if let velocity {
            for index in notes.indices where notes[index].pitch == pitch && notes[index].startTick == tick {
                notes[index].velocity = velocity
            }
        } else {
            notes.removeAll { $0.pitch == pitch && $0.startTick == tick }
        }

        // MIDITrack reconciles explicit gaps and grows the owning region once.
        track.notes = notes
        var next = song
        next.current = track
        guard next.hasSafeLoopExpansion else { return }
        song = next
    }
}
