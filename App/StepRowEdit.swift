import Foundation

enum StepRowEdit: CaseIterable {
    case rotateLeft, rotateRight, reverse, clear, fill, randomize, mute, unmute

    func apply(to song: inout MIDIComposition, page: StepPage, pitch: Int) {
        guard song.tracks.indices.contains(song.active), (0...127).contains(pitch),
              page.division > 0, page.start >= 0, page.start < page.end, page.end <= song.endTick,
              song.hasSafeLoopExpansion else { return }
        var track = song.current
        let starts = (0..<page.count).map { page.start + $0 * page.division }
        var occupied = Set<Int>()
        func collect(_ notes: [MIDINote]) {
            for note in notes where note.pitch == pitch && page.column(at: note.startTick) != nil {
                if self == .mute && note.isMuted || self == .unmute && !note.isMuted { continue }
                occupied.insert(note.startTick)
            }
        }
        collect(track.notes)
        collect(track.loopNotes(in: page.start..<page.end))

        // Permute whole cells, including stacked notes, so randomization never
        // merges two attacks and preserves the original pattern's density.
        let targets: [Int]
        switch self {
        case .rotateLeft: targets = starts.indices.map { starts[($0 + starts.count - 1) % starts.count] }
        case .rotateRight: targets = Array(starts.dropFirst()) + [starts[0]]
        case .reverse: targets = Array(starts.reversed())
        case .randomize:
            let shuffled = starts.shuffled()
            let changed = zip(starts, shuffled).contains { from, to in occupied.contains(from) && from != to }
            targets = changed ? shuffled : Array(starts.dropFirst()) + [starts[0]]
        case .clear, .fill, .mute, .unmute: targets = starts
        }
        var edits = [Int: Int]()
        for (start, target) in zip(starts, targets) {
            if self == .fill {
                if !occupied.contains(start) { edits[start] = start }
            } else if occupied.contains(start) && (target != start || self == .clear || self == .mute || self == .unmute) {
                edits[start] = target
            }
        }
        guard !edits.isEmpty else { return }

        // Page commands must not propagate to another page. Unlink only the
        // loops actually supplying or receiving a changed attack.
        let touched = Set(edits.keys).union(edits.values)
        for loop in track.loopedRegions where touched.contains(where: loop.ticks.contains) {
            track.makeLoopEditable(loop.id)
        }
        var notes = track.notes
        switch self {
        case .clear:
            notes.removeAll { $0.pitch == pitch && edits[$0.startTick] != nil }
        case .fill:
            for tick in edits.keys.sorted() {
                var end = min(page.end, tick + page.division)
                if let next = track.regionLayout?.first(where: { $0.startTick > tick }) {
                    end = min(end, next.startTick)
                }
                for note in track.notes where note.pitch == pitch && note.startTick > tick {
                    end = min(end, note.startTick)
                }
                notes.append(MIDINote(pitch: pitch, startTick: tick, durationTicks: end - tick))
            }
        case .mute, .unmute:
            for i in notes.indices where notes[i].pitch == pitch && edits[notes[i].startTick] != nil {
                notes[i].isMuted = self == .mute
            }
        case .rotateLeft, .rotateRight, .reverse, .randomize:
            for i in notes.indices where notes[i].pitch == pitch {
                let old = notes[i]
                guard let target = edits[old.startTick] else { continue }
                notes[i].startTick = target
                notes[i].durationTicks = min(old.durationTicks, song.endTick - target)
                if let original = old.originalTick {
                    let shifted = original + (target - old.startTick)
                    if (0..<song.endTick).contains(shifted) { notes[i].originalTick = shifted }
                }
            }
        }
        if self != .clear && self != .mute && self != .unmute {
            notes.sort { $0.startTick < $1.startTick }
        }
        track.notes = notes
        song.current = track
    }
}
