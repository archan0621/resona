import Foundation

enum NoteTrim {
    enum Target { case selected, following, repeated }
    case removeOverlap(Target)
    case legato(Target, offset: Int)
    case startAt(Int), endAt(Int), length(Int), nudge(Int)

    // Walk backwards by onset so simultaneous voices never trim each other.
    func neighbors(in notes: [MIDINote], selection: QuantizeSelection) -> [UUID: Int] {
        let target: Target
        switch self {
        case .removeOverlap(let scope), .legato(let scope, _): target = scope
        default: return [:]
        }
        let candidates = notes.filter { note in
            if target != .selected { return true }
            if let time = selection.time { return time.contains(note.startTick) }
            return !selection.regions.isEmpty || selection.notes.contains(note.id)
        }.sorted { $0.startTick > $1.startTick }
        var result = [UUID: Int]()
        var next = [Int: Int]()
        var first = 0
        while first < candidates.count {
            let tick = candidates[first].startTick
            var end = first
            while end < candidates.count && candidates[end].startTick == tick { end += 1 }
            for note in candidates[first..<end] {
                result[note.id] = next[target == .repeated ? note.pitch : 0]
            }
            for note in candidates[first..<end] {
                next[target == .repeated ? note.pitch : 0] = tick
            }
            first = end
        }
        return result
    }

    func apply(to note: MIDINote, next: Int?, bounds: Range<Int>) -> MIDINote {
        let start = note.startTick
        let end = start + note.durationTicks
        var copy = note
        let target: Int
        switch self {
        case .removeOverlap:
            guard let next, end > next - 8 else { return note }
            target = next - 8
        case .legato(_, let offset):
            guard let next else { return note }
            target = next + offset
        case .startAt(let tick):
            guard bounds.contains(tick), tick < end else { return note }
            copy.startTick = tick
            copy.durationTicks = end - tick
            return copy
        case .endAt(let tick):
            guard tick > start, tick <= bounds.upperBound else { return note }
            target = tick
        case .length(let ticks): target = start + ticks
        case .nudge(let ticks): target = end + ticks
        }
        copy.durationTicks = max(1, min(target, bounds.upperBound) - start)
        return copy
    }
}

enum NoteEdge { case start, end }
enum LengthMode { case relative, align, equal }

extension MIDIComposition {
    mutating func resizeNotes(_ originals: [UUID: MIDINote], anchor: UUID, edge: NoteEdge,
                              mode: LengthMode, ticks: Int, across: Bool = false,
                              constrainToRegion: Bool = false) {
        guard let handle = originals[anchor] else { return }
        var blocks = [UUID: MIDIRegion]()
        for index in tracks.indices where across || index == active {
            let layout = tracks[index].regions
            for event in tracks[index].notes {
                guard let note = originals[event.id] else { continue }
                blocks[note.id] = layout.first { $0.ticks.contains(note.startTick) }
            }
        }
        let limit = endTick
        var low = -limit
        var high = limit
        for note in originals.values {
            let block = blocks[note.id]
            let start = block?.startTick ?? 0
            let end = constrainToRegion || block?.loopPeriod != nil ? block?.sourceEnd ?? limit : limit
            let stop = note.startTick + note.durationTicks
            switch (mode, edge) {
            case (.relative, .start):
                low = max(low, start - note.startTick)
                high = min(high, note.durationTicks - 1)
            case (.relative, .end):
                low = max(low, 1 - note.durationTicks)
                high = min(high, end - stop)
            case (.align, .start):
                low = max(low, start)
                high = min(high, stop - 1)
            case (.align, .end):
                low = max(low, note.startTick + 1)
                high = min(high, end)
            case (.equal, _):
                low = 1
                high = min(high, edge == .start ? stop - start : end - note.startTick)
            }
        }
        guard low <= high else { return }
        let desired: Int
        switch mode {
        case .relative: desired = ticks
        case .align: desired = handle.startTick + ticks + (edge == .end ? handle.durationTicks : 0)
        case .equal: desired = handle.durationTicks + (edge == .end ? ticks : -ticks)
        }
        let value = min(high, max(low, desired))
        editRollNotes(across: across) { current in
            guard var note = originals[current.id] else { return current }
            let stop = note.startTick + note.durationTicks
            switch mode {
            case .relative: note.durationTicks += edge == .end ? value : -value
            case .align: note.durationTicks = edge == .end ? value - note.startTick : stop - value
            case .equal: note.durationTicks = value
            }
            if edge == .start { note.startTick = stop - note.durationTicks }
            return note
        }
    }
}
