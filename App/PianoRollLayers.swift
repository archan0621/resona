import Foundation

enum RollScope: Equatable {
    case track, regions(Set<RegionKey>), project

    struct Layer {
        let index: Int
        let track: UUID
        let blocks: [MIDIRegion]
        let notes: [MIDINote]

        func repeats() -> [MIDINote] {
            let loops = blocks.filter { $0.loopPeriod != nil }
            guard !loops.isEmpty else { return [] }
            return notes.flatMap { note in
                loops.first { $0.ticks.contains(note.startTick) }?.repeats(of: note) ?? []
            }
        }
    }

    // Draw the active instrument last and give it priority when notes coincide.
    func layers(in song: MIDIComposition) -> [Layer] {
        var result = [Layer]()
        let order = self == .track ? [song.active] : song.tracks.indices.filter { $0 != song.active } + [song.active]
        for index in order {
            let part = song.tracks[index]
            if case .regions(let keys) = self {
                let blocks = part.regions.filter { keys.contains(RegionKey(track: part.id, region: $0.id)) }
                guard !blocks.isEmpty else { continue }
                result.append(Layer(index: index, track: part.id, blocks: blocks,
                                    notes: part.noteScope(time: nil, regions: keys)))
            } else {
                result.append(Layer(index: index, track: part.id, blocks: part.regions, notes: part.notes))
            }
        }
        return result
    }
}

struct RollNotes {
    let lanes: [UUID: [MIDINote]]
    let ticks: Range<Int>

    init?(_ song: MIDIComposition, ids: Set<UUID>) {
        guard !ids.isEmpty else { return nil }
        var lanes = [UUID: [MIDINote]]()
        var start = Int.max
        var end = 0
        for part in song.tracks {
            let notes = part.notes.filter { ids.contains($0.id) }
            if notes.isEmpty { continue }
            lanes[part.id] = notes
            for note in notes {
                start = min(start, note.startTick)
                end = max(end, note.startTick + note.durationTicks)
            }
        }
        guard start < end else { return nil }
        self.lanes = lanes
        ticks = start..<end
    }

    func excerpt(in song: MIDIComposition) -> MIDIComposition? {
        let unit = MIDIComposition.ticksPerBar
        var result = MIDIComposition(bpm: song.bpm, bars: (ticks.count + unit - 1) / unit)
        result.keyChanges = song.keys(in: ticks)
        result.tracks = song.tracks.compactMap { source in
            guard let events = lanes[source.id] else { return nil }
            var part = source
            // Chase the shared selection start while the source's loop layout is still available.
            part.controls = source.clippedControls(to: ticks)
            part.accompaniment = nil
            part.performance = nil
            part.regionLayout = nil
            part.regionBars = nil
            part.notes = events.map { event in
                var note = event
                note.startTick -= ticks.lowerBound
                return note
            }
            return part
        }
        return result.tracks.isEmpty ? nil : result
    }

    func paste(into song: inout MIDIComposition, at start: Int) -> Set<UUID>? {
        let unit = MIDIComposition.ticksPerBar
        guard start >= 0, start <= 1024 * unit - ticks.count,
              Set(lanes.keys).isSubset(of: Set(song.tracks.map(\.id))) else { return nil }
        var ids = Set<UUID>()
        for index in song.tracks.indices {
            guard let notes = lanes[song.tracks[index].id] else { continue }
            let copies = notes.map { note in
                var copy = note
                copy.id = UUID()
                copy.startTick += start - ticks.lowerBound
                ids.insert(copy.id)
                return copy
            }
            song.tracks[index].notes += copies
        }
        song.bars = max(song.bars, (start + ticks.count + unit - 1) / unit)
        return ids
    }
}

extension MIDIComposition {
    mutating func editRollNotes(across: Bool, _ edit: (MIDINote) -> MIDINote?) {
        for index in tracks.indices where across || index == active {
            let edited = tracks[index].notes.compactMap(edit)
            if edited != tracks[index].notes { tracks[index].notes = edited }
        }
    }

    mutating func transposeRoll(_ ids: Set<UUID>, by step: Int) -> Bool {
        guard let selection = RollNotes(self, ids: ids),
              selection.lanes.values.joined().allSatisfy({ (0...127).contains($0.pitch + step) }) else { return false }
        editRollNotes(across: true) { event in
            var note = event
            if ids.contains(note.id) { note.pitch += step }
            return note
        }
        return true
    }
}
