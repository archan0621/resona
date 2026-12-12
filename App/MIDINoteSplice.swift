import Foundation

enum NoteSplice {
    case split(at: Int)
    case divide(every: Int)
    case join

    // The first repeated cut defines a duration, so quantize its distance
    // from the attack. A one-off cut still follows the absolute ruler.
    static func cutTick(_ raw: Double, anchor: MIDINote, step: Int, repeating: Bool, meter: MIDIMeter = .common) -> Int {
        let origin = repeating ? anchor.startTick : 0
        guard step > 0 else { return origin }
        if !repeating && raw >= 0 {
            let cell = meter.cell(at: Int(raw), step: step)
            return raw - Double(cell.lowerBound) < Double(cell.count) / 2 ? cell.lowerBound : cell.upperBound
        }
        return origin + Int(((raw - Double(origin)) / Double(step)).rounded()) * step
    }

    // Playback and export expand loops. Bound the extra attacks allocated by
    // one synchronous edit, including a possible partial final iteration.
    static let divisionLimit = 262_144

    func exceedsDivisionLimit(in song: MIDIComposition, scope: RollScope, ids: Set<UUID>) -> Bool {
        guard case .divide(let length) = self, length > 0 else { return false }
        var remaining = Self.divisionLimit
        for layer in scope.layers(in: song) {
            let blocks = layer.blocks.sorted { $0.startTick < $1.startTick }
            var index = 0
            let targets = layer.notes.filter { ids.contains($0.id) && $0.durationTicks > length }
            for note in targets.sorted(by: { $0.startTick < $1.startTick }) {
                while index < blocks.count && blocks[index].endTick <= note.startTick { index += 1 }
                guard index < blocks.count else { break }
                let block = blocks[index]
                guard note.startTick >= block.startTick, note.startTick + note.durationTicks <= block.sourceEnd else { continue }
                let extra = (note.durationTicks - 1) / length
                if let period = block.loopPeriod {
                    let span = block.endTick - note.startTick
                    remaining -= (span / period) * extra + min(extra, max(0, span % period - 1) / length)
                } else {
                    remaining -= extra
                }
                if remaining < 0 { return true }
            }
        }
        return false
    }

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

    // Ties cannot cross tracks, regions, changes in mute state or unselected attacks.
    private func joined(_ notes: [MIDINote], ids: Set<UUID>, through end: Int) -> [MIDINote] {
        var heads = [Int: Int]()
        var result = [MIDINote]()
        for note in notes {
            if !ids.contains(note.id) || note.startTick + note.durationTicks > end {
                heads[note.pitch] = nil
            } else if let i = heads[note.pitch], result[i].isMuted == note.isMuted {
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
        guard !ids.isEmpty, !exceedsDivisionLimit(in: song, scope: scope, ids: ids) else { return nil }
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
                    result = joined(events, ids: targets, through: block.sourceEnd)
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
