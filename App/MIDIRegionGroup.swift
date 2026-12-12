import Foundation

struct RegionKey: Hashable {
    let track: UUID
    let region: UUID
}

/// Keep the original track offsets and absolute note times until the drop or paste.
struct MIDIRegionGroup {
    struct Lane {
        let index: Int
        let track: UUID
        let regions: [MIDIRegion]
        let notes: [MIDINote]
        let controls: [MIDIRegionControls]
        let hasMIDIContent: Bool
    }

    let lanes: [Lane]
    let ticks: Range<Int>
    var firstTrack: Int { lanes[0].index }
    var hasMIDIContent: Bool { lanes.contains(where: \.hasMIDIContent) }

    init?(_ song: MIDIComposition, selection: Set<RegionKey>) {
        guard !selection.isEmpty else { return nil }
        let tracks = Set(selection.map(\.track))
        var lanes: [Lane] = []
        for (index, part) in song.tracks.enumerated() where tracks.contains(part.id) {
            let blocks = part.regions.filter { selection.contains(RegionKey(track: part.id, region: $0.id)) }
            guard !blocks.isEmpty else { continue }
            let notes = part.notes.filter { note in blocks.contains { $0.ticks.contains(note.startTick) } }
            let expanded = part.expandedControls
            let controls = blocks.map { MIDIRegionControls($0, playback: expanded) }
            // A chased value alone does not turn an empty region into an exportable performance.
            let audible = blocks.filter { !$0.isMuted }
            let hasContent = notes.contains { note in
                !note.isMuted && audible.contains { $0.ticks.contains(note.startTick) }
            } || part.controls.contains { point in
                audible.contains { $0.ticks.contains(point.tick) }
            }
            lanes.append(Lane(index: index, track: part.id, regions: blocks, notes: notes,
                              controls: controls, hasMIDIContent: hasContent))
        }
        let blocks = lanes.flatMap(\.regions)
        guard blocks.count == selection.count, let first = blocks.map(\.startTick).min(),
              let last = blocks.map(\.endTick).max() else { return nil }
        self.lanes = lanes
        ticks = first..<last
    }

    func canPlace(in song: MIDIComposition, delta: Int, rows: Int, copy: Bool) -> Bool {
        let limit = song.endTick
        guard delta >= -ticks.lowerBound, delta <= limit - ticks.upperBound,
              rows >= -firstTrack, let last = lanes.last, rows < song.tracks.count - last.index else { return false }
        for lane in lanes {
            let target = song.tracks[lane.index + rows]
            guard !lane.notes.contains(where: { $0.startTick + $0.durationTicks + delta > limit }) else { return false }
            if target.isPlaceholder && rows != 0 { continue }
            // All selected originals vacate their slots simultaneously during a move.
            let vacated = copy ? [] : lanes.first { $0.track == target.id }?.regions ?? []
            let occupied = target.regions.filter { !vacated.contains($0) }
            for block in lane.regions {
                let range = (block.startTick + delta)..<(block.endTick + delta)
                if occupied.contains(where: { $0.ticks.overlaps(range) }) { return false }
            }
        }
        return true
    }

    func excerpt(in song: MIDIComposition) -> MIDIComposition? {
        let meter = song.meter.excerpt(in: ticks)
        var result = MIDIComposition(bpm: song.bpm, bars: meter.bars(covering: ticks.count), meter: meter)
        result.copyTempo(from: song, in: ticks)
        result.keyChanges = song.keys(in: ticks)
        result.markers = song.markers(in: ticks)
        result.tracks = lanes.compactMap { lane in
            guard lane.hasMIDIContent else { return nil }
            var track = song.tracks[lane.index]
            // Copy operations retain muted data. For export, chase the audible
            // timeline so a muted bend cannot leak into a later selected block.
            let audible = lane.regions.filter { !$0.isMuted }
            let playback = track.playbackControls
            let expression = audible.map { MIDIRegionControls($0, playback: playback) }
            track.accompaniment = nil
            track.controls = []
            track.placeControls(expression, delta: 0)
            track.regionLayout = audible
            track.regionBars = nil
            track.notes = lane.notes.filter { note in
                !note.isMuted && audible.contains { $0.ticks.contains(note.startTick) }
            }
            let events = track.playbackNotes
            track.controls = track.clippedControls(to: ticks)
            track.regionLayout = nil
            track.notes = events.compactMap { original in
                guard let block = audible.first(where: { $0.ticks.contains(original.startTick) }) else { return nil }
                var note = original
                note.durationTicks = min(note.durationTicks, block.endTick - original.startTick)
                note.startTick -= ticks.lowerBound
                return note
            }
            return track
        }
        return result.tracks.isEmpty ? nil : result
    }
}

extension MIDIComposition {
    mutating func setRegionsMuted(_ keys: Set<RegionKey>, muted: Bool) {
        guard !keys.isEmpty else { return }
        let selected = Dictionary(grouping: keys, by: \.track)
        for index in tracks.indices {
            var track = tracks[index]
            guard let items = selected[track.id] else { continue }
            let ids = Set(items.map(\.region))
            var layout = track.regions
            let original = layout
            for i in layout.indices where ids.contains(layout[i].id) {
                layout[i].isMuted = muted
            }
            guard layout != original else { continue }
            // A mute is a playback property. Keep any generated part linked.
            track.regionLayout = layout == [track.implicitRegion] ? nil : layout
            track.accompaniment = tracks[index].accompaniment
            track.performance = tracks[index].performance
            tracks[index] = track
        }
    }

    mutating func removeRegions(_ selection: Set<RegionKey>) {
        guard let group = MIDIRegionGroup(self, selection: selection) else { return }
        removeGroup(group)
    }

    private mutating func removeGroup(_ group: MIDIRegionGroup) {
        for lane in group.lanes {
            let ids = Set(lane.notes.map(\.id))
            var track = tracks[lane.index]
            track.removeControls(in: lane.regions)
            track.regionLayout = track.regions.filter { !lane.regions.contains($0) }
            track.regionBars = nil
            track.notes.removeAll { ids.contains($0.id) }
            tracks[lane.index] = track
        }
    }

    /// Build a complete replacement before publishing it to the workspace and undo manager.
    mutating func placeGroup(_ group: MIDIRegionGroup, delta: Int, rows: Int, copy: Bool) -> Set<RegionKey>? {
        guard group.canPlace(in: self, delta: delta, rows: rows, copy: copy) else { return nil }
        if !copy {
            guard group.lanes.allSatisfy({ lane in
                tracks.indices.contains(lane.index) && tracks[lane.index].id == lane.track &&
                    lane.regions.allSatisfy(tracks[lane.index].regions.contains)
            }) else { return nil }
        }
        var result = self
        if !copy { result.removeGroup(group) }
        var selection = Set<RegionKey>()
        for lane in group.lanes {
            let index = lane.index + rows
            var track = result.tracks[index]
            var layout = track.isPlaceholder && rows != 0 ? [] : track.regions
            for var block in lane.regions {
                block.startTick += delta
                if copy { block.id = UUID() }
                guard !layout.contains(where: { $0.id == block.id }) else { return nil }
                layout.append(block)
                selection.insert(RegionKey(track: track.id, region: block.id))
            }
            track.placeControls(lane.controls, delta: delta)
            track.regionLayout = layout.sorted { $0.startTick < $1.startTick }
            var notes = track.notes
            var ids = Set(notes.map(\.id))
            for var note in lane.notes {
                note.startTick += delta
                if copy { note.id = UUID() }
                guard ids.insert(note.id).inserted else { return nil }
                notes.append(note)
            }
            track.notes = notes.sorted { $0.startTick < $1.startTick }
            result.tracks[index] = track
        }
        guard result.hasSafeLoopExpansion else { return nil }
        result.active = group.firstTrack + rows
        self = result
        return selection
    }
}

extension MIDIComposition {
    // Join across empty space, never across an intervening unselected region.
    // Validate every instrument first so a rejected lane leaves the others alone.
    private func joinRanges(_ keys: Set<RegionKey>) -> [Int: ClosedRange<Int>]? {
        guard keys.count >= 2 else { return nil }
        let grouped = Dictionary(grouping: keys, by: \.track)
        var ranges = [Int: ClosedRange<Int>]()
        for (index, part) in tracks.enumerated() {
            guard let items = grouped[part.id] else { continue }
            let ids = Set(items.map(\.region))
            let layout = part.regions
            let indices = layout.indices.filter { ids.contains(layout[$0].id) }
            guard let first = indices.first, let last = indices.last,
                  indices.count == items.count, last - first + 1 == items.count,
                  indices.allSatisfy({ layout[$0].isMuted == layout[first].isMuted }) else { return nil }
            ranges[index] = first...last
        }
        guard ranges.count == grouped.count, ranges.values.contains(where: { $0.count > 1 }) else { return nil }
        return ranges
    }

    func canJoinRegions(_ keys: Set<RegionKey>) -> Bool { joinRanges(keys) != nil }

    @discardableResult
    mutating func joinRegions(_ keys: Set<RegionKey>) -> Set<RegionKey>? {
        guard let ranges = joinRanges(keys) else { return nil }
        var selection = Set<RegionKey>()
        for (index, range) in ranges {
            var part = tracks[index]
            var joined = part.regions[range.lowerBound]
            selection.insert(RegionKey(track: part.id, region: joined.id))
            guard range.count > 1 else { continue }
            // A single loop period cannot describe independent source regions.
            // Materialize the selected passes before replacing their boundaries.
            for block in part.regions[range] where block.loopPeriod != nil {
                part.makeLoopEditable(block.id)
            }
            var layout = part.regions
            joined.loopPeriod = nil
            joined.durationTicks = layout[range.upperBound].endTick - joined.startTick
            layout.replaceSubrange(range, with: [joined])
            part.regionLayout = layout
            tracks[index] = part
        }
        return selection
    }
}

/// Transient playback isolation. Always project from the document, never from
/// a previous monitor mix, so leaving solo restores every track and region.
struct MIDIRegionSolo: Equatable {
    enum Mode: Equatable { case off, follow, locked }

    private(set) var mode: Mode = .off
    private var snapshot = Set<RegionKey>()

    mutating func toggle(lock: Bool, selection: Set<RegionKey>) {
        if lock && mode != .locked {
            mode = .locked
            snapshot = selection
        } else if mode == .off {
            mode = .follow
        } else {
            reset()
        }
    }

    mutating func reset() {
        mode = .off
        snapshot.removeAll()
    }

    func targets(in song: MIDIComposition, selection: Set<RegionKey>) -> Set<RegionKey> {
        guard mode != .off else { return [] }
        let requested = mode == .locked ? snapshot : selection
        guard !requested.isEmpty else { return [] }
        let tracks = Set(requested.map(\.track))
        var valid = Set<RegionKey>()
        for part in song.tracks where tracks.contains(part.id) {
            if let layout = part.regionLayout {
                for block in layout {
                    let key = RegionKey(track: part.id, region: block.id)
                    if requested.contains(key) { valid.insert(key) }
                }
            } else {
                // An implicit region shares the track ID. Its length would
                // require a full note scan but does not affect membership.
                let key = RegionKey(track: part.id, region: part.id)
                if requested.contains(key) { valid.insert(key) }
            }
        }
        return valid
    }

    func monitoring(_ song: MIDIComposition, selection: Set<RegionKey>) -> MIDIComposition {
        guard mode != .off else { return song }
        let keys = targets(in: song, selection: selection)
        let selectedTracks = Set(keys.map(\.track))
        var mix = song
        for index in mix.stems.indices {
            mix.stems[index].muted = true
            mix.stems[index].solo = false
        }
        for (index, source) in song.tracks.enumerated() {
            var part = source
            part.solo = false
            if !selectedTracks.contains(part.id) {
                part.muted = true
            } else if !part.muted, var layout = part.regionLayout {
                var changed = false
                for i in layout.indices where !layout[i].isMuted {
                    if !keys.contains(RegionKey(track: part.id, region: layout[i].id)) {
                        layout[i].isMuted = true
                        changed = true
                    }
                }
                if changed {
                    part.regionLayout = layout
                    part.accompaniment = source.accompaniment
                    part.performance = source.performance
                }
            }
            mix.tracks[index] = part
        }
        return mix
    }
}
