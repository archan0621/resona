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

    // Count only generated events. A long recording without loops has no expansion cost.
    // Check bounds before any addition because project data can still be unvalidated.
    fileprivate func fitsLoopBudget(_ remaining: inout Int) -> Bool {
        guard let layout = regionLayout, layout.contains(where: { $0.loopPeriod != nil }) else { return true }
        let limit = meter.tick(atBar: 1024)
        var previous = 0
        for block in layout {
            guard block.startTick >= previous, block.startTick < limit, block.durationTicks > 0,
                  block.durationTicks <= limit - block.startTick else { return false }
            if let period = block.loopPeriod, period <= 0 || period >= block.durationTicks { return false }
            previous = block.endTick
        }
        func loop(at tick: Int) -> MIDIRegion? {
            var lo = 0
            var hi = layout.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if layout[mid].endTick <= tick { lo = mid + 1 } else { hi = mid }
            }
            guard lo < layout.count, layout[lo].loopPeriod != nil, layout[lo].startTick <= tick else { return nil }
            return layout[lo]
        }
        for note in notes {
            guard let block = loop(at: note.startTick) else { continue }
            // A note in the repeat portion would force reconciliation to flatten it.
            guard note.startTick < block.sourceEnd else { return false }
            remaining -= (block.endTick - 1 - note.startTick) / block.sourceLength
            if remaining < 0 { return false }
        }
        var lastBlock: UUID?
        var lanes = Set<MIDIControlPoint.Kind>()
        for point in controls {
            guard let block = loop(at: point.tick), point.tick < block.sourceEnd else { continue }
            if lastBlock != block.id {
                lastBlock = block.id
                lanes.removeAll(keepingCapacity: true)
            }
            remaining -= (block.endTick - 1 - point.tick) / block.sourceLength
            // A lane without a downbeat event may need one reset per pass.
            if lanes.insert(point.kind).inserted && point.tick != block.startTick {
                remaining -= (block.durationTicks - 1) / block.sourceLength
            }
            if remaining < 0 { return false }
        }
        return true
    }

    func loopNotes(in range: Range<Int>? = nil) -> [MIDINote] {
        let loops = loopedRegions
        guard !loops.isEmpty else { return [] }
        return notes.flatMap { note in
            loops.first { $0.ticks.contains(note.startTick) }?.repeats(of: note, in: range) ?? []
        }
    }

    // Most edits share the same layout storage. Only loops and muted spans
    // change the sounding timeline when a region layout is edited.
    func hasSamePlaybackLayout(as other: MIDITrack) -> Bool {
        guard regionLayout != other.regionLayout else { return true }
        // An adjacent region can take ownership of a muted phrase's terminal reset.
        if regionLayout?.contains(where: \.isMuted) == true || other.regionLayout?.contains(where: \.isMuted) == true {
            return false
        }
        let a = (regionLayout ?? []).lazy.filter { $0.loopPeriod != nil }
        let b = (other.regionLayout ?? []).lazy.filter { $0.loopPeriod != nil }
        return a.elementsEqual(b) { left, right in
            left.startTick == right.startTick && left.durationTicks == right.durationTicks &&
                left.loopPeriod == right.loopPeriod
        }
    }

    var expandedNotes: [MIDINote] { projectedNotes(includingMuted: true) }
    var playbackNotes: [MIDINote] { projectedNotes(includingMuted: false) }

    private func projectedNotes(includingMuted: Bool) -> [MIDINote] {
        let blocks = regionLayout?.filter { $0.loopPeriod != nil || (!includingMuted && $0.isMuted) } ?? []
        guard !blocks.isEmpty else {
            if includingMuted || !notes.contains(where: \.isMuted) { return notes }
            return notes.filter { !$0.isMuted }
        }
        var events: [MIDINote] = []
        events.reserveCapacity(notes.count)
        // Notes need not be sorted. Region layouts are ordered and disjoint.
        for var note in notes where includingMuted || !note.isMuted {
            var lo = 0
            var hi = blocks.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if blocks[mid].endTick <= note.startTick { lo = mid + 1 } else { hi = mid }
            }
            if lo < blocks.count, blocks[lo].ticks.contains(note.startTick) {
                let block = blocks[lo]
                if block.isMuted && !includingMuted { continue }
                note.durationTicks = min(note.durationTicks, block.sourceEnd - note.startTick)
                events += block.repeats(of: note)
            }
            events.append(note)
        }
        if blocks.contains(where: { $0.loopPeriod != nil }) { events.sort { $0.startTick < $1.startTick } }
        return events
    }

    @discardableResult
    mutating func setLoop(_ id: UUID, until requested: Int?, limit: Int) -> Bool {
        var layout = regions
        guard (1...1024).contains(limit), let index = layout.firstIndex(where: { $0.id == id }) else { return false }
        let region = layout[index]
        let next = index + 1 < layout.count ? layout[index + 1].startTick : meter.tick(atBar: limit)
        let end = max(region.sourceEnd, min(next, requested ?? region.sourceEnd))
        layout[index].loopPeriod = end > region.sourceEnd ? region.sourceLength : nil
        layout[index].durationTicks = end - region.startTick
        var candidate = self
        candidate.moveControlResets(at: region.endTick, to: end)
        candidate.regionLayout = layout
        var remaining = MIDIComposition.loopEventLimit
        guard candidate.fitsLoopBudget(&remaining) else { return false }
        if end == region.sourceEnd { candidate.reconcileRegions() }
        self = candidate
        return true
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
        if !controls.isEmpty {
            let repeats = expandedControls.filter { (block.sourceEnd..<block.endTick).contains($0.tick) }
            controls += repeats
        }
        layout[index].loopPeriod = nil
        regionLayout = layout
        notes = output.sorted { $0.startTick < $1.startTick }
    }
}

extension MIDIComposition {
    static let loopEventLimit = 500_000

    var hasSafeLoopExpansion: Bool {
        var remaining = Self.loopEventLimit
        return tracks.allSatisfy { $0.fitsLoopBudget(&remaining) }
    }

    @discardableResult
    mutating func toggleLoops(_ selection: Set<RegionKey>) -> Bool {
        guard !selection.isEmpty else { return false }
        var selected = [(Int, MIDIRegion)]()
        let ids = Set(selection.map(\.track))
        for (index, track) in tracks.enumerated() where ids.contains(track.id) {
            for block in track.regions where selection.contains(RegionKey(track: track.id, region: block.id)) {
                selected.append((index, block))
            }
        }
        guard selected.count == selection.count else { return false }
        let disable = selected.allSatisfy { $0.1.loopPeriod != nil }
        let target = disable ? nil : endTick
        var candidate = self
        for (index, region) in selected {
            guard candidate.tracks[index].setLoop(region.id, until: target, limit: bars) else { return false }
        }
        guard candidate.hasSafeLoopExpansion else { return false }
        self = candidate
        return true
    }
}

extension MIDITrack {
    var expandedControls: [MIDIControlPoint] { projectedControls(includingMuted: true) }
    var playbackControls: [MIDIControlPoint] { projectedControls(includingMuted: false) }

    private func projectedControls(includingMuted: Bool) -> [MIDIControlPoint] {
        // Restore each pass's incoming state unless an event at offset zero sets it.
        let points = controls
        guard !points.isEmpty, let blocks = regionLayout else { return points }
        guard blocks.contains(where: { $0.loopPeriod != nil || (!includingMuted && $0.isMuted) }) else { return points }
        var result = [MIDIControlPoint]()
        var state = [MIDIControlPoint.Kind: Int]()
        var cursor = 0
        for (index, block) in blocks.enumerated() {
            let mute = block.isMuted && !includingMuted
            guard mute || block.loopPeriod != nil else { continue }
            while cursor < points.count && points[cursor].tick < block.startTick {
                let point = points[cursor]
                state[point.kind] = point.value
                result.append(point)
                cursor += 1
            }
            if mute {
                var suppressed = Set<MIDIControlPoint.Kind>()
                while cursor < points.count && points[cursor].tick < block.endTick {
                    suppressed.insert(points[cursor].kind)
                    cursor += 1
                }
                // A trailing reset in a gap belongs to the muted phrase. At a
                // shared boundary the following region owns its attack values.
                if index + 1 == blocks.count || blocks[index + 1].startTick != block.endTick {
                    while cursor < points.count && points[cursor].tick == block.endTick {
                        let point = points[cursor]
                        cursor += 1
                        if suppressed.contains(point.kind), point.value == point.kind.neutral || point.value == state[point.kind] { continue }
                        state[point.kind] = point.value
                        result.append(point)
                    }
                }
                continue
            }
            guard let period = block.loopPeriod else { continue }
            let initial = state
            let first = cursor
            while cursor < points.count && points[cursor].tick < block.sourceEnd {
                let point = points[cursor]
                result.append(point)
                state[point.kind] = point.value
                cursor += 1
            }
            let source = points[first..<cursor]
            guard !source.isEmpty else { continue }
            let resets = MIDIControlPoint.Kind.allCases.filter { kind in
                initial[kind, default: kind.neutral] != state[kind, default: kind.neutral] &&
                !source.contains { $0.kind == kind && $0.tick == block.startTick }
            }
            for start in stride(from: block.sourceEnd, to: block.endTick, by: period) {
                for kind in resets {
                    let value = initial[kind, default: kind.neutral]
                    result.append(MIDIControlPoint(tick: start, kind: kind, value: value))
                    state[kind] = value
                }
                for var point in source {
                    point.tick += start - block.startTick
                    if point.tick >= block.endTick { break }
                    result.append(point)
                    state[point.kind] = point.value
                }
            }
        }
        result.append(contentsOf: points[cursor...])
        // Preserve explicit input within a repeated pass in preference to the projection.
        return MIDIControlPoint.ordered(result)
    }
}
