import Foundation

/// A note selection uses its natural span. A time selection also includes surrounding rests.
struct MIDIPhrase {
    let range: Range<Int>
    let notes: [MIDINote]
    let timeSelection: Bool

    init?(_ track: MIDITrack, ids: Set<UUID>, time: Range<Int>?, span: Range<Int>? = nil) {
        timeSelection = ids.isEmpty
        if !ids.isEmpty {
            let selected = track.notes.filter { ids.contains($0.id) }
            guard let start = selected.map(\.startTick).min(),
                  let end = selected.map({ $0.startTick + $0.durationTicks }).max() else { return nil }
            if let span, span.lowerBound <= start, span.upperBound >= end {
                range = span
            } else {
                range = start..<end
            }
            notes = track.clipped(to: range, including: ids, includeMuted: true)
        } else {
            guard let time, !time.isEmpty else { return nil }
            range = time
            notes = track.clipped(to: time, includeMuted: true)
        }
        if notes.isEmpty { return nil }
    }

    func copies(at tick: Int) -> [MIDINote] {
        notes.map { note in
            var copy = MIDINote(pitch: note.pitch, startTick: tick + note.startTick,
                                durationTicks: note.durationTicks, velocity: note.velocity)
            copy.isMuted = note.isMuted
            return copy
        }
    }
}

extension MIDIComposition {
    mutating func paste(_ phrase: MIDIPhrase, at tick: Int) -> Set<UUID>? {
        let unit = Self.ticksPerBar
        guard tick >= 0, tick <= 1024 * unit - phrase.range.count else { return nil }
        let copies = phrase.copies(at: tick)
        bars = max(bars, (tick + phrase.range.count + unit - 1) / unit)
        notes = (notes + copies).sorted { $0.startTick < $1.startTick }
        return Set(copies.map(\.id))
    }

    mutating func cut(_ phrase: MIDIPhrase) {
        let range = phrase.range
        if phrase.timeSelection {
            for block in current.loopedRegions where block.ticks.overlaps(range) {
                current.makeLoopEditable(block.id)
            }
        }
        let ids = Set(phrase.notes.map(\.id))
        var remaining: [MIDINote] = []
        for note in notes {
            let intersects = note.startTick < range.upperBound && note.startTick + note.durationTicks > range.lowerBound
            guard phrase.timeSelection ? intersects : ids.contains(note.id) else {
                remaining.append(note)
                continue
            }
            let end = note.startTick + note.durationTicks
            if note.startTick < range.lowerBound {
                var left = note
                left.durationTicks = range.lowerBound - note.startTick
                remaining.append(left)
            }
            if end > range.upperBound {
                var right = note
                if note.startTick < range.lowerBound { right.id = UUID() }
                right.startTick = range.upperBound
                right.durationTicks = end - range.upperBound
                remaining.append(right)
            }
        }
        notes = remaining.sorted { $0.startTick < $1.startTick }
    }
}

extension MIDIComposition {
    /// Keep intervals intact even when just one voice would cross the MIDI range.
    mutating func transpose(_ ids: Set<UUID>, by semitones: Int) -> Bool {
        guard !ids.isEmpty, (-127...127).contains(semitones) else { return false }
        var changed = notes
        var found = false
        for index in changed.indices where ids.contains(changed[index].id) {
            let pitch = changed[index].pitch + semitones
            guard (0...127).contains(pitch) else { return false }
            changed[index].pitch = pitch
            found = true
        }
        if found { notes = changed }
        return found
    }
}
