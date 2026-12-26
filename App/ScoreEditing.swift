import Foundation

enum ScoreEditing {
    @discardableResult
    static func insert(into song: inout MIDIComposition, tick: Int, pitch: Int, duration: Int, velocity: Int) -> UUID? {
        guard song.tracks.indices.contains(song.active), (0..<song.endTick).contains(tick),
              (0...127).contains(pitch), (1...127).contains(velocity), duration > 0,
              song.hasSafeLoopExpansion else { return nil }
        var candidate = song
        var track = song.current
        var end = song.endTick
        if let layout = track.regionLayout, let block = layout.first(where: { $0.endTick > tick }) {
            if tick < block.startTick {
                end = block.startTick
            } else if tick >= block.sourceEnd {
                // Writing into a repeat makes that loop independent, just like recording there.
                track.makeLoopEditable(block.id)
                end = block.endTick
            } else {
                end = block.sourceEnd
            }
        }
        let note = MIDINote(pitch: pitch, startTick: tick, durationTicks: min(duration, end - tick), velocity: velocity)
        track.notes.append(note)
        candidate.current = track
        guard candidate.hasSafeLoopExpansion else { return nil }
        song = candidate
        return note.id
    }

    @discardableResult
    static func move(in song: inout MIDIComposition, ids: Set<UUID>, ticks: Int, semitones: Int) -> Bool {
        edit(&song, ids: ids) { notes, selection in
            // Clamp the group once so chords retain their intervals and rhythmic spacing.
            var delta = ticks
            var transpose = semitones
            for (index, bounds) in selection {
                let note = notes[index]
                let low = bounds.lowerBound - note.startTick
                let high = max(0, bounds.upperBound - note.startTick - note.durationTicks)
                delta = min(high, max(low, delta))
                transpose = min(127 - note.pitch, max(-note.pitch, transpose))
            }
            for (index, _) in selection {
                notes[index].startTick += delta
                notes[index].pitch += transpose
            }
        }
    }

    @discardableResult
    static func resize(in song: inout MIDIComposition, ids: Set<UUID>, duration: Int) -> Bool {
        guard duration > 0 else { return false }
        return edit(&song, ids: ids) { notes, selection in
            for (index, bounds) in selection {
                let remaining = bounds.upperBound - notes[index].startTick
                notes[index].durationTicks = min(duration, remaining)
            }
        }
    }

    private static func edit(_ song: inout MIDIComposition, ids: Set<UUID>,
                             change: (inout [MIDINote], [(Int, Range<Int>)]) -> Void) -> Bool {
        guard !ids.isEmpty, song.tracks.indices.contains(song.active) else { return false }
        let track = song.current
        let timeline = 0..<song.endTick
        var notes = track.notes
        var selection = [(Int, Range<Int>)]()
        for index in notes.indices where ids.contains(notes[index].id) {
            let tick = notes[index].startTick
            guard timeline.contains(tick) else { return false }
            var bounds = timeline
            if let layout = track.regionLayout {
                // Layouts are ordered and disjoint, but notes need not be sorted.
                var low = 0
                var high = layout.count
                while low < high {
                    let mid = (low + high) / 2
                    if layout[mid].endTick <= tick { low = mid + 1 } else { high = mid }
                }
                guard low < layout.count else { return false }
                let block = layout[low]
                bounds = block.startTick..<block.sourceEnd
                guard bounds.contains(tick) else { return false }
            }
            selection.append((index, bounds))
        }
        guard selection.count == ids.count else { return false }
        change(&notes, selection)
        guard notes != track.notes else { return false }
        var candidate = song
        candidate.notes = notes
        guard candidate.hasSafeLoopExpansion else { return false }
        song = candidate
        return true
    }
}
