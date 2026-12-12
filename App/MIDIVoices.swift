import Foundation

enum VoiceSplit { case copy, move, pitch, voice }

struct MIDIVoices {
    let chords: [[MIDINote]]

    init(_ notes: [MIDINote], tolerance: Int = 0) {
        let ordered = notes.sorted { $0.startTick < $1.startTick }
        var groups = [[MIDINote]]()
        var index = 0
        while index < ordered.count {
            let first = ordered[index]
            var stop = index + 1
            var end = first.startTick + first.durationTicks
            // Anchor to the first attack to keep rolled chords from swallowing a scale.
            while stop < ordered.count, ordered[stop].startTick - first.startTick <= tolerance,
                  ordered[stop].startTick < end {
                end = min(end, ordered[stop].startTick + ordered[stop].durationTicks)
                stop += 1
            }
            groups.append(ordered[index..<stop].sorted { $0.pitch > $1.pitch })
            index = stop
        }
        chords = groups
    }

    func outside(highest: Bool) -> Set<UUID> {
        Set(chords.compactMap { (highest ? $0.first : $0.last)?.id })
    }
}

extension MIDITrack {
    func noteScope(time: Range<Int>?, regions selection: Set<RegionKey>) -> [MIDINote] {
        if let time { return notes.filter { time.contains($0.startTick) } }
        guard !selection.isEmpty else { return notes }
        let blocks = regions.filter { selection.contains(RegionKey(track: id, region: $0.id)) }
        return notes.filter { note in blocks.contains { $0.ticks.contains(note.startTick) } }
    }

    // Keep voices in separate regions independent even with loose chord timing.
    func voices(_ notes: [MIDINote], tolerance: Int) -> [MIDIVoices] {
        guard tolerance > 0, regions.count > 1 else { return [MIDIVoices(notes, tolerance: tolerance)] }
        let layout = regions
        var index = 0
        var buckets = [Int: [MIDINote]]()
        for note in notes.sorted(by: { $0.startTick < $1.startTick }) {
            while index + 1 < layout.count && layout[index + 1].startTick <= note.startTick { index += 1 }
            buckets[index, default: []].append(note)
        }
        return buckets.sorted { $0.key < $1.key }.map { MIDIVoices($0.value, tolerance: tolerance) }
    }

    private func partition(_ events: [MIDINote], by mode: VoiceSplit, tolerance: Int) -> [(String, [MIDINote])] {
        switch mode {
        case .copy, .move: return [("Selection", events)]
        case .pitch:
            let groups = Dictionary(grouping: events, by: \.pitch)
            return groups.sorted { $0.key < $1.key }.map { (MIDINote.name($0.key), $0.value) }
        case .voice:
            var parts = [[MIDINote]]()
            for region in voices(events, tolerance: tolerance) {
                for chord in region.chords {
                    for (rank, note) in chord.enumerated() {
                        if rank == parts.count { parts.append([]) }
                        parts[rank].append(note)
                    }
                }
            }
            return parts.enumerated().map { ("Voice \($0.offset + 1)", $0.element) }
        }
    }

    func separated(_ ids: Set<UUID>, by mode: VoiceSplit, tolerance: Int) -> [MIDITrack] {
        let chosen = notes.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return [] }
        let groups = partition(chosen, by: mode, tolerance: tolerance)
        guard groups.count > 1 || mode == .copy || mode == .move else { return [] }
        let layout = regions
        return groups.map { label, events in
            var part = self
            part.id = UUID()
            part.accompaniment = nil
            part.performance = nil
            part.rename("\(title) · \(label)")
            part.regionBars = nil
            let starts = events.map(\.startTick).sorted()
            var cursor = 0
            part.regionLayout = layout.compactMap { block in
                while cursor < starts.count && starts[cursor] < block.startTick { cursor += 1 }
                guard cursor < starts.count, block.ticks.contains(starts[cursor]) else { return nil }
                var copy = block
                copy.id = UUID()
                return copy
            }
            part.notes = events.map { note in
                var copy = note
                if mode == .copy { copy.id = UUID() }
                return copy
            }
            return part
        }
    }
}

extension MIDIComposition {
    // Build complete replacements before touching the song so a split is one undo step.
    mutating func separate(_ selection: [UUID: Set<UUID>], by mode: VoiceSplit, tolerance: Int = 0) -> Set<RegionKey> {
        var output = [MIDITrack]()
        var keys = Set<RegionKey>()
        var target: Int?
        for source in tracks {
            guard let ids = selection[source.id] else { output.append(source); continue }
            var parts = source.separated(ids, by: mode, tolerance: tolerance)
            guard !parts.isEmpty else { output.append(source); continue }
            let keep = source.notes.filter { !ids.contains($0.id) }
            let reuse = keep.isEmpty && (mode == .pitch || mode == .voice)
            if reuse {
                parts[0].id = source.id
                parts[0].regionLayout = source.regions
            } else if mode == .copy {
                output.append(source)
            } else {
                var original = source
                let movedStarts = source.notes.filter { ids.contains($0.id) }.map(\.startTick).sorted()
                let keptStarts = keep.map(\.startTick).sorted()
                var moved = 0
                var kept = 0
                original.regionLayout = source.regions.filter { block in
                    while moved < movedStarts.count && movedStarts[moved] < block.startTick { moved += 1 }
                    while kept < keptStarts.count && keptStarts[kept] < block.startTick { kept += 1 }
                    let touched = moved < movedStarts.count && block.ticks.contains(movedStarts[moved])
                    return !touched || (kept < keptStarts.count && block.ticks.contains(keptStarts[kept]))
                }
                original.notes = keep
                output.append(original)
            }
            if target == nil || source.id == current.id { target = output.count }
            for part in parts {
                for block in part.regions { keys.insert(RegionKey(track: part.id, region: block.id)) }
            }
            output += parts
        }
        guard let target, output.count < 65535 else { return [] }
        tracks = output
        active = target
        return keys
    }
}
