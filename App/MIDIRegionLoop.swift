import Foundation

extension MIDIRegion {
    var sourceLength: Int { loopPeriod ?? durationTicks }
    var sourceEnd: Int { startTick + sourceLength }

    /// Project the source into each repeat. Partial final iterations end at the loop boundary.
    func repeats(of note: MIDINote, in range: Range<Int>? = nil) -> [MIDINote] {
        guard let period = loopPeriod, period > 0, (startTick..<sourceEnd).contains(note.startTick) else { return [] }
        let stop = min(range?.upperBound ?? endTick, endTick)
        let first = max(1, ((range?.lowerBound ?? startTick) - startTick) / period)
        var result: [MIDINote] = []
        var start = note.startTick + first * period
        while start < stop {
            var copy = note
            copy.id = UUID()
            copy.startTick = start
            copy.durationTicks = min(note.durationTicks, sourceEnd - note.startTick, endTick - start)
            if let original = note.originalTick, (startTick..<sourceEnd).contains(original) {
                let shifted = original + start - note.startTick
                if shifted + copy.durationTicks <= endTick { copy.originalTick = shifted }
            }
            result.append(copy)
            start += period
        }
        return result
    }
}

extension MIDITrack {
    var loopedRegions: [MIDIRegion] { regionLayout?.filter { $0.loopPeriod != nil } ?? [] }

    func loopNotes(in range: Range<Int>? = nil) -> [MIDINote] {
        let loops = loopedRegions
        guard !loops.isEmpty else { return [] }
        return notes.flatMap { note in
            loops.first { $0.ticks.contains(note.startTick) }?.repeats(of: note, in: range) ?? []
        }
    }

    var playbackNotes: [MIDINote] {
        let loops = loopedRegions
        guard !loops.isEmpty else { return notes }
        var events: [MIDINote] = []
        for var note in notes {
            if let block = loops.first(where: { $0.ticks.contains(note.startTick) }) {
                note.durationTicks = min(note.durationTicks, block.sourceEnd - note.startTick)
                events += block.repeats(of: note)
            }
            events.append(note)
        }
        return events.sorted { $0.startTick < $1.startTick }
    }

    mutating func setLoop(_ id: UUID, until requested: Int?, limit: Int) {
        var layout = regions
        guard let index = layout.firstIndex(where: { $0.id == id }) else { return }
        let region = layout[index]
        let next = index + 1 < layout.count ? layout[index + 1].startTick : limit * MIDIComposition.ticksPerBar
        let end = max(region.sourceEnd, min(next, requested ?? region.sourceEnd))
        layout[index].loopPeriod = end > region.sourceEnd ? region.sourceLength : nil
        layout[index].durationTicks = end - region.startTick
        regionLayout = layout
        if end == region.sourceEnd { reconcileRegions() }
    }

    /// Materialize only this loop, leaving other linked regions intact.
    mutating func makeLoopEditable(_ id: UUID) {
        guard var layout = regionLayout, let index = layout.firstIndex(where: { $0.id == id }),
              layout[index].loopPeriod != nil else { return }
        let block = layout[index]
        var output: [MIDINote] = []
        for var note in notes {
            if (block.startTick..<block.sourceEnd).contains(note.startTick) {
                note.durationTicks = min(note.durationTicks, block.sourceEnd - note.startTick)
                output.append(contentsOf: block.repeats(of: note))
            }
            output.append(note)
        }
        layout[index].loopPeriod = nil
        regionLayout = layout
        notes = output.sorted { $0.startTick < $1.startTick }
    }
}

extension MIDIComposition {
    mutating func toggleLoops(_ selection: Set<RegionKey>) {
        guard let group = MIDIRegionGroup(self, selection: selection) else { return }
        let disable = group.lanes.flatMap(\.regions).allSatisfy { $0.loopPeriod != nil }
        for lane in group.lanes {
            for region in lane.regions {
                tracks[lane.index].setLoop(region.id, until: disable ? nil : bars * Self.ticksPerBar, limit: bars)
            }
        }
    }
}
