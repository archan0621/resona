import Foundation

enum RollScope: Equatable {
    case track, regions(Set<RegionKey>), project

    var isRegionSelection: Bool {
        if case .regions = self { return true }
        return false
    }

    func pencilSpan(in region: MIDIRegion?, cell: Range<Int>, end: Int) -> Range<Int> {
        var start = cell.lowerBound
        var stop = end
        if let region {
            if self != .track || region.loopPeriod != nil { start = max(start, region.startTick) }
            if isRegionSelection || region.loopPeriod != nil { stop = min(stop, region.sourceEnd) }
        }
        return start..<min(stop, start + MIDIComposition.ticksPerBeat)
    }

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
        let meter = song.meter.excerpt(in: ticks)
        var result = MIDIComposition(bpm: song.bpm, bars: meter.bars(covering: ticks.count), meter: meter)
        result.copyTempo(from: song, in: ticks)
        result.keyChanges = song.keys(in: ticks)
        result.markers = song.markers(in: ticks)
        result.tracks = song.tracks.compactMap { source in
            guard let selected = lanes[source.id] else { return nil }
            let events = selected.filter { !source.isSilenced($0) }
            guard !events.isEmpty else { return nil }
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
        guard start >= 0, start <= song.meter.tick(atBar: 1024) - ticks.count,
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
        song.bars = max(song.bars, song.meter.bars(covering: start + ticks.count))
        return ids
    }
}

extension MIDITrack {
    // Track mute and solo affect monitoring only. Note and region mutes also affect exports.
    func isSilenced(_ note: MIDINote) -> Bool {
        note.isMuted || region(atAttack: note.startTick)?.isMuted == true
    }

    private func region(atAttack tick: Int) -> MIDIRegion? {
        guard let blocks = regionLayout else { return nil }
        var low = 0
        var high = blocks.count
        while low < high {
            let middle = (low + high) / 2
            let block = blocks[middle]
            if tick < block.startTick { high = middle }
            else if tick >= block.endTick { low = middle + 1 }
            else { return block }
        }
        return nil
    }

    // Count attacks directly on the unrolled timeline without allocating repeat notes.
    // Only a partial match requires unlinking a source to change its mute flag.
    private func muteTargets(in range: Range<Int>, visit: (MIDINote, Int, UUID?) -> Void) {
        guard !range.isEmpty else { return }
        for note in notes where note.startTick < range.upperBound {
            let start = note.startTick
            if let region = region(atAttack: start), let period = region.loopPeriod, period > 0 {
                func count(before tick: Int) -> Int {
                    tick <= start ? 0 : 1 + (tick - start - 1) / period
                }
                let stop = min(region.endTick, range.upperBound)
                let selected = count(before: stop) - count(before: range.lowerBound)
                guard selected > 0 else { continue }
                let partial = selected < count(before: region.endTick)
                visit(note, selected, partial ? region.id : nil)
            } else if range.contains(start) {
                visit(note, 1, nil)
            }
        }
    }

    func muteRangeSummary(_ range: Range<Int>) -> (count: Int, allMuted: Bool) {
        var count = 0
        var allMuted = true
        muteTargets(in: range) { note, occurrences, _ in
            count += occurrences
            allMuted = allMuted && note.isMuted
        }
        return (count, count > 0 && allMuted)
    }

    mutating func setRangeMuted(_ range: Range<Int>, muted: Bool) {
        var detach = Set<UUID>()
        var changed = false
        muteTargets(in: range) { note, _, partial in
            guard note.isMuted != muted else { return }
            changed = true
            if let partial { detach.insert(partial) }
        }
        guard changed else { return }
        for region in detach { makeLoopEditable(region) }
        var edited = notes
        for index in edited.indices where edited[index].isMuted != muted && range.contains(edited[index].startTick) {
            edited[index].isMuted = muted
        }
        notes = edited
    }
}

extension MIDIComposition {
    mutating func setNotesMuted(_ ids: Set<UUID>, muted: Bool, across: Bool) {
        guard !ids.isEmpty else { return }
        editRollNotes(across: across) { note in
            guard ids.contains(note.id), note.isMuted != muted else { return note }
            var changed = note
            changed.isMuted = muted
            return changed
        }
    }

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
