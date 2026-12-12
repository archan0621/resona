import Foundation

enum NoteSplice {
    case split(at: Int)
    case divide(every: Int)
    case join

    private func pieces(_ note: MIDINote, through end: Int) -> [MIDINote] {
        let first: Int
        let stride: Int
        switch self {
        case .split(let tick):
            first = tick
            stride = note.durationTicks
        case .divide(let length):
            guard length > 0, length < note.durationTicks else { return [note] }
            first = note.startTick + length
            stride = length
        case .join: return [note]
        }
        guard first > note.startTick, first < end else { return [note] }
        var left = note
        left.durationTicks = first - note.startTick
        var result = [left]
        var start = first
        while start < end {
            var copy = note
            copy.id = UUID()
            copy.startTick = start
            copy.durationTicks = min(stride, end - start)
            result.append(copy)
            start += stride
        }
        return result
    }

    // A new track, region or unselected attack of the same pitch breaks a tie.
    private func joined(_ notes: [MIDINote], ids: Set<UUID>) -> [MIDINote] {
        var heads = [Int: Int]()
        var result = [MIDINote]()
        for note in notes {
            if !ids.contains(note.id) {
                heads[note.pitch] = nil
            } else if let i = heads[note.pitch] {
                result[i].durationTicks = max(result[i].durationTicks, note.startTick + note.durationTicks - result[i].startTick)
                continue
            } else {
                heads[note.pitch] = result.count
            }
            result.append(note)
        }
        return result
    }

    /// Return the surviving selection, or nil if no edit was possible.
    func apply(to song: inout MIDIComposition, scope: RollScope, ids: Set<UUID>) -> Set<UUID>? {
        guard !ids.isEmpty else { return nil }
        var selection = Set<UUID>()
        var changed = false
        for layer in scope.layers(in: song) {
            let targets = Set(layer.notes.lazy.map(\.id).filter(ids.contains))
            guard !targets.isEmpty else { continue }
            selection.formUnion(targets)
            let part = song.tracks[layer.index]
            var output = [MIDINote]()
            var removed = Set<UUID>()
            let sorted = layer.notes.sorted { $0.startTick < $1.startTick }
            var cursor = 0
            for block in layer.blocks.sorted(by: { $0.startTick < $1.startTick }) {
                while cursor < sorted.count && sorted[cursor].startTick < block.startTick { cursor += 1 }
                let begin = cursor
                while cursor < sorted.count && sorted[cursor].startTick < block.endTick { cursor += 1 }
                let events = Array(sorted[begin..<cursor])
                guard events.contains(where: { targets.contains($0.id) }) else { continue }
                let result: [MIDINote]
                switch self {
                case .join:
                    result = joined(events, ids: targets)
                case .split, .divide:
                    result = events.flatMap { note in
                        guard targets.contains(note.id) else { return [note] }
                        let end = note.startTick + note.durationTicks
                        guard end <= block.sourceEnd else { return [note] }
                        return pieces(note, through: end)
                    }
                }
                guard result.count != events.count else { continue }
                let original = Set(events.map(\.id))
                removed.formUnion(original)
                output.append(contentsOf: result)
                selection.subtract(original)
                selection.formUnion(result.lazy.map(\.id).filter { targets.contains($0) || !original.contains($0) })
            }
            if !removed.isEmpty {
                output.append(contentsOf: part.notes.filter { !removed.contains($0.id) })
                song.tracks[layer.index].notes = output.sorted { $0.startTick < $1.startTick }
                changed = true
            }
        }
        return changed ? selection : nil
    }
}
