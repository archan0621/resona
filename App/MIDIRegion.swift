import Foundation

struct MIDIRegion: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var start: Int
    var bars: Int

    var end: Int { start + bars }
    var range: Range<Int> { start..<end }
    var ticks: Range<Int> {
        (start * MIDIComposition.ticksPerBar)..<(end * MIDIComposition.ticksPerBar)
    }
}

extension MIDITrack {
    // Note times stay absolute so the sequencer, piano roll and file writer share one timeline.
    var regions: [MIDIRegion] {
        regionLayout ?? [MIDIRegion(id: id, start: 0, bars: max(minimumBars, regionBars ?? 1))]
    }

    // Reconcile edits in gaps once when notes change, not for each playback frame.
    mutating func reconcileRegions() {
        guard var layout = regionLayout else { return }
        let unit = MIDIComposition.ticksPerBar
        var ends: [Int: Int] = [:]
        for note in notes {
            let start = note.startTick / unit
            let end = (note.startTick + note.durationTicks + unit - 1) / unit
            ends[start] = max(ends[start] ?? 0, end)
        }
        var next = 0
        for start in ends.keys.sorted() {
            while next < layout.count && layout[next].start <= start { next += 1 }
            let end = ends[start] ?? start + 1
            let limit = next < layout.count ? min(end, layout[next].start) : end
            if next > 0, layout[next - 1].range.contains(start) {
                let index = next - 1
                layout[index].bars = max(layout[index].bars, limit - layout[index].start)
            } else {
                layout.insert(MIDIRegion(start: start, bars: limit - start), at: next)
                next += 1
            }
        }
        regionLayout = layout
    }

    func canPlace(_ target: Range<Int>, excluding source: UUID? = nil, limit: Int) -> Bool {
        !target.isEmpty && target.lowerBound >= 0 && target.upperBound <= limit &&
            !regions.contains { $0.id != source && $0.range.overlaps(target) }
    }

    @discardableResult
    mutating func createRegion(_ range: Range<Int>, limit: Int) -> UUID? {
        guard canPlace(range, limit: limit) else { return nil }
        let region = MIDIRegion(start: range.lowerBound, bars: range.count)
        regionLayout = (regions + [region]).sorted { $0.start < $1.start }
        return region.id
    }

    @discardableResult
    mutating func placeRegion(_ id: UUID, at start: Int, copy: Bool, limit: Int) -> UUID? {
        var layout = regions
        guard let index = layout.firstIndex(where: { $0.id == id }) else { return nil }
        let original = layout[index]
        guard canPlace(start..<(start + original.bars), excluding: copy ? nil : id, limit: limit) else {
            return nil
        }
        var target = original
        target.start = start
        if copy { target.id = UUID() } else { layout.remove(at: index) }
        let delta = (start - original.start) * MIDIComposition.ticksPerBar
        var shifted = notes.filter { original.ticks.contains($0.startTick) }
        for i in shifted.indices {
            shifted[i].startTick += delta
            if copy { shifted[i].id = UUID() }
        }
        guard shifted.allSatisfy({ $0.startTick + $0.durationTicks <= limit * MIDIComposition.ticksPerBar })
        else { return nil }
        if !copy { notes.removeAll { original.ticks.contains($0.startTick) } }
        notes.append(contentsOf: shifted)
        notes.sort { $0.startTick < $1.startTick }
        regionLayout = (layout + [target]).sorted { $0.start < $1.start }
        return target.id
    }

    mutating func resizeRegion(_ id: UUID, bars: Int, limit: Int) {
        var layout = regions
        guard let index = layout.firstIndex(where: { $0.id == id }) else { return }
        let region = layout[index]
        let next = index + 1 < layout.count ? layout[index + 1].start : limit
        let last = notes.filter { region.ticks.contains($0.startTick) }
            .map { $0.startTick + $0.durationTicks }.max() ?? 0
        let unit = MIDIComposition.ticksPerBar
        let required = (last + unit - 1) / unit - region.start
        layout[index].bars = min(next - region.start, max(1, required, bars))
        regionLayout = layout
    }

    mutating func removeRegion(_ id: UUID) {
        var layout = regions
        guard let index = layout.firstIndex(where: { $0.id == id }) else { return }
        let removed = layout.remove(at: index)
        notes.removeAll { removed.ticks.contains($0.startTick) }
        regionLayout = layout
        regionBars = nil
    }

    @discardableResult
    mutating func splitRegion(at bar: Int) -> UUID? {
        var layout = regions
        guard let index = layout.firstIndex(where: { $0.start < bar && bar < $0.end }) else { return nil }
        let right = MIDIRegion(start: bar, bars: layout[index].end - bar)
        layout[index].bars = bar - layout[index].start
        layout.insert(right, at: index + 1)
        let split = bar * MIDIComposition.ticksPerBar
        var updated = notes
        for i in notes.indices {
            let note = notes[i]
            let end = note.startTick + note.durationTicks
            if note.startTick < split && split < end {
                updated[i].durationTicks = split - note.startTick
                updated.append(MIDINote(pitch: note.pitch, startTick: split,
                                      durationTicks: end - split, velocity: note.velocity))
            }
        }
        notes = updated.sorted { $0.startTick < $1.startTick }
        regionLayout = layout
        return right.id
    }
}

extension MIDIComposition {
    func canTransfer(_ region: MIDIRegion, from source: Int, to destination: Int,
                     at start: Int, copy: Bool) -> Bool {
        guard tracks.indices.contains(source), tracks.indices.contains(destination),
              tracks[source].regions.contains(region), start >= 0, start <= bars - region.bars else {
            return false
        }
        let delta = (start - region.start) * Self.ticksPerBar
        guard !tracks[source].notes.contains(where: {
            region.ticks.contains($0.startTick) && $0.startTick + $0.durationTicks + delta > bars * Self.ticksPerBar
        }) else { return false }
        let target = tracks[destination]
        if source != destination && target.isPlaceholder { return true }
        return target.canPlace(start..<(start + region.bars),
                               excluding: source == destination && !copy ? region.id : nil, limit: bars)
    }

    @discardableResult
    mutating func transfer(_ region: MIDIRegion, from source: Int, to destination: Int,
                           at start: Int, copy: Bool) -> UUID? {
        guard canTransfer(region, from: source, to: destination, at: start, copy: copy) else { return nil }
        if source == destination {
            return tracks[source].placeRegion(region.id, at: start, copy: copy, limit: bars)
        }
        var target = tracks[destination]
        var layout = target.isPlaceholder ? [] : target.regions
        let block = MIDIRegion(id: copy ? UUID() : region.id, start: start, bars: region.bars)
        layout.append(block)
        target.regionLayout = layout.sorted { $0.start < $1.start }
        let shifted = tracks[source].notes.compactMap { note -> MIDINote? in
            guard region.ticks.contains(note.startTick) else { return nil }
            var result = note
            if copy { result.id = UUID() }
            result.startTick += (start - region.start) * Self.ticksPerBar
            return result
        }
        target.notes = (target.notes + shifted).sorted { $0.startTick < $1.startTick }
        if !copy { tracks[source].removeRegion(region.id) }
        tracks[destination] = target
        active = destination
        return block.id
    }
}

private extension MIDITrack {
    var isPlaceholder: Bool { notes.isEmpty && regionLayout == nil && regionBars == nil }
}

extension MIDITrack {
    func snappedSelection(from start: Double, to end: Double, step: Int) -> (id: UUID, ticks: Range<Int>)? {
        guard step > 0, start != end else { return nil }
        let first = Int(start.rounded()) * step
        let last = Int(end.rounded()) * step
        // At a shared edge the drag direction determines which region owns the selection.
        let anchor = first == last ? Int(floor(start)) * step : (end < start ? first - 1 : first)
        guard let region = regions.first(where: { $0.ticks.contains(anchor) }) else { return nil }
        let range = first == last ? anchor..<(anchor + step) : min(first, last)..<max(first, last)
        let clipped = range.clamped(to: region.ticks)
        return clipped.isEmpty ? nil : (region.id, clipped)
    }
}
