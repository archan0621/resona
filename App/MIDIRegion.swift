import Foundation

extension MIDIMeter {
    /// Preserve a mid-bar offset when changing a length in whole bars. If the
    /// destination bar is shorter, stop at its end instead of crossing another bar.
    func tick(_ start: Int, advancingBars count: Int) -> Int {
        let source = bar(at: start)
        let destination = range(ofBar: source + count)
        let offset = start - tick(atBar: source)
        return destination.lowerBound + min(offset, destination.count)
    }
}

struct MIDIRegion: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var startTick: Int
    var durationTicks: Int
    var loopPeriod: Int?
    private var muted: Bool?

    var isMuted: Bool {
        get { muted == true }
        set { muted = newValue ? true : nil }
    }

    var endTick: Int { startTick + durationTicks }
    var ticks: Range<Int> { startTick..<endTick }
    // Enclosing bars are for overview culling and project length only.
    var range: Range<Int> { range(in: .common) }

    func range(in meter: MIDIMeter) -> Range<Int> {
        meter.bar(at: startTick)..<meter.bars(covering: endTick)
    }

    init(id: UUID = UUID(), startTick: Int, durationTicks: Int) {
        self.id = id
        self.startTick = startTick
        self.durationTicks = durationTicks
    }

    init(id: UUID = UUID(), start: Int, bars: Int, meter: MIDIMeter = .common) {
        let first = (0...1024).contains(start) ? meter.tick(atBar: start) : -1
        let valid = first >= 0 && (1...1024).contains(bars)
        self.init(id: id, startTick: first, durationTicks: valid ? meter.tick(atBar: start + bars) - first : 0)
    }

    init(from decoder: Decoder) throws {
        enum Keys: CodingKey { case id, start, bars, startTick, durationTicks, loopPeriod, muted }
        let values = try decoder.container(keyedBy: Keys.self)
        let id = try values.decode(UUID.self, forKey: .id)
        let tickBased = values.contains(.startTick) || values.contains(.durationTicks)
        if tickBased {
            try self.init(id: id, startTick: values.decode(Int.self, forKey: .startTick),
                          durationTicks: values.decode(Int.self, forKey: .durationTicks))
        } else {
            try self.init(id: id, start: values.decode(Int.self, forKey: .start),
                          bars: values.decode(Int.self, forKey: .bars))
        }
        isMuted = try values.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        loopPeriod = try values.decodeIfPresent(Int.self, forKey: .loopPeriod)
        if let loopPeriod, loopPeriod <= 0 || loopPeriod >= durationTicks {
            throw DecodingError.dataCorruptedError(forKey: .loopPeriod, in: values,
                                                   debugDescription: "Invalid MIDI loop period")
        }
        let limit = 1024 * (tickBased ? MIDIMeter.maxBarTicks : MIDIMeter.common.barTicks)
        guard (0..<limit).contains(startTick), durationTicks > 0, durationTicks <= limit - startTick else {
            throw DecodingError.dataCorruptedError(forKey: .durationTicks, in: values,
                                                   debugDescription: "Invalid MIDI region bounds")
        }
    }
}

extension MIDITrack {
    // Note times stay absolute so the sequencer, piano roll and file writer share one timeline.
    var regions: [MIDIRegion] {
        regionLayout ?? [implicitRegion]
    }

    var implicitRegion: MIDIRegion {
        MIDIRegion(id: id, start: 0, bars: max(minimumBars, regionBars ?? 1), meter: meter)
    }

    // Reconcile edits in gaps once when notes change, not for each playback frame.
    mutating func reconcileRegions() {
        guard var layout = regionLayout else { return }
        // Pasting or recording into a repeat turns it into independently editable notes.
        if let loop = layout.first(where: { block in
            block.loopPeriod != nil && notes.contains { (block.sourceEnd..<block.endTick).contains($0.startTick) }
        }) {
            makeLoopEditable(loop.id)
            return
        }
        var next = 0
        for note in notes.sorted(by: { $0.startTick < $1.startTick }) {
            let tick = note.startTick
            while next < layout.count && layout[next].startTick <= tick { next += 1 }
            let end = tick + note.durationTicks
            let ceiling = next < layout.count ? layout[next].startTick : Int.max
            if next > 0, layout[next - 1].ticks.contains(tick) {
                let index = next - 1
                let newEnd = min(end, ceiling)
                layout[index].durationTicks = max(layout[index].durationTicks, newEnd - layout[index].startTick)
            } else {
                // Fill only the free part of a bar when a new note lands in a gap.
                let previous = next > 0 ? layout[next - 1].endTick : 0
                let start = max(previous, meter.tick(atBar: meter.bar(at: tick)))
                let limit = min(ceiling, meter.tick(atBar: meter.bars(covering: end)))
                layout.insert(MIDIRegion(startTick: start, durationTicks: limit - start), at: next)
                next += 1
            }
        }
        regionLayout = layout
    }

    func canPlaceTicks(_ target: Range<Int>, excluding source: UUID? = nil, limit: Int) -> Bool {
        !target.isEmpty && target.lowerBound >= 0 && target.upperBound <= meter.tick(atBar: limit) &&
            !regions.contains { $0.id != source && $0.ticks.overlaps(target) }
    }

    @discardableResult
    mutating func createRegion(_ range: Range<Int>, limit: Int) -> UUID? {
        guard range.lowerBound >= 0, range.upperBound <= limit else { return nil }
        let ticks = meter.tick(atBar: range.lowerBound)..<meter.tick(atBar: range.upperBound)
        return createRegion(ticks: ticks, limit: limit)
    }

    func canCreateRegion(ticks: Range<Int>, limit: Int) -> Bool {
        canPlaceTicks(ticks, excluding: isPlaceholder ? id : nil, limit: limit)
    }

    @discardableResult
    mutating func createRegion(ticks: Range<Int>, limit: Int) -> UUID? {
        guard canCreateRegion(ticks: ticks, limit: limit) else { return nil }
        let region = MIDIRegion(startTick: ticks.lowerBound, durationTicks: ticks.count)
        regionLayout = ((isPlaceholder ? [] : regions) + [region]).sorted { $0.startTick < $1.startTick }
        return region.id
    }

    func enclosingRegion(for ticks: Range<Int>) -> MIDIRegion? {
        guard !ticks.isEmpty, !isPlaceholder else { return nil }
        return regions.first { $0.startTick <= ticks.lowerBound && $0.endTick >= ticks.upperBound }
    }

    @discardableResult
    mutating func isolateRegion(_ ticks: Range<Int>) -> UUID? {
        guard let source = enclosingRegion(for: ticks) else { return nil }
        if ticks.upperBound < source.endTick { splitRegion(atTick: ticks.upperBound) }
        if ticks.lowerBound > source.startTick { return splitRegion(atTick: ticks.lowerBound) }
        return source.id
    }

    @discardableResult
    mutating func placeRegion(_ id: UUID, at start: Int, copy: Bool, limit: Int) -> UUID? {
        guard (0..<limit).contains(start) else { return nil }
        return placeRegion(id, atTick: meter.tick(atBar: start), copy: copy, limit: limit)
    }

    @discardableResult
    mutating func placeRegion(_ id: UUID, atTick start: Int, copy: Bool, limit: Int) -> UUID? {
        var layout = regions
        guard let index = layout.firstIndex(where: { $0.id == id }) else { return nil }
        let original = layout[index]
        guard canPlaceTicks(start..<(start + original.durationTicks), excluding: copy ? nil : id, limit: limit)
        else { return nil }
        var target = original
        target.startTick = start
        if copy { target.id = UUID() } else { layout.remove(at: index) }
        let delta = start - original.startTick
        var shifted = notes.filter { original.ticks.contains($0.startTick) }
        for i in shifted.indices {
            shifted[i].startTick += delta
            if copy { shifted[i].id = UUID() }
        }
        guard shifted.allSatisfy({ $0.startTick + $0.durationTicks <= meter.tick(atBar: limit) })
        else { return nil }
        let expression = MIDIRegionControls(original, playback: expandedControls)
        if !copy { removeControls(in: [original]) }
        placeControls([expression], delta: delta)
        let kept = copy ? notes : notes.filter { !original.ticks.contains($0.startTick) }
        regionLayout = (layout + [target]).sorted { $0.startTick < $1.startTick }
        notes = (kept + shifted).sorted { $0.startTick < $1.startTick }
        return target.id
    }

    mutating func resizeRegion(_ id: UUID, bars: Int, limit: Int) {
        guard let start = regions.first(where: { $0.id == id })?.startTick else { return }
        let end = meter.tick(start, advancingBars: max(0, min(limit, bars)))
        resizeRegion(id, durationTicks: end - start, limit: limit)
    }

    @discardableResult
    mutating func resizeRegion(_ id: UUID, durationTicks: Int, limit: Int) -> Bool {
        var layout = regions
        guard let index = layout.firstIndex(where: { $0.id == id }) else { return false }
        let region = layout[index]
        let next = index + 1 < layout.count ? layout[index + 1].startTick : meter.tick(atBar: limit)
        if region.loopPeriod != nil {
            return setLoop(id, until: region.startTick + durationTicks, limit: limit)
        }
        let last = notes.filter { region.ticks.contains($0.startTick) }
            .map { $0.startTick + $0.durationTicks }.max() ?? 0
        let controlEnd = controls.last { region.ticks.contains($0.tick) }.map { $0.tick + 1 } ?? 0
        layout[index].durationTicks = min(next - region.startTick, max(1, max(controlEnd, last) - region.startTick, durationTicks))
        moveControlResets(at: region.endTick, to: layout[index].endTick)
        regionLayout = layout
        return true
    }

    mutating func resizeRegionStart(_ id: UUID, to tick: Int) {
        var layout = regions
        guard let index = layout.firstIndex(where: { $0.id == id }) else { return }
        let region = layout[index]
        guard region.loopPeriod == nil else { return }
        let previous = index > 0 ? layout[index - 1].endTick : 0
        let first = notes.lazy.map(\.startTick).filter { region.ticks.contains($0) }.min() ?? region.endTick - 1
        let controlStart = controls.first { region.ticks.contains($0.tick) }?.tick ?? first
        let start = max(previous, min(first, controlStart, tick))
        layout[index].startTick = start
        layout[index].durationTicks = region.endTick - start
        regionLayout = layout
    }

    mutating func removeRegion(_ id: UUID) {
        var layout = regions
        guard let index = layout.firstIndex(where: { $0.id == id }) else { return }
        let removed = layout.remove(at: index)
        removeControls(in: [removed])
        notes.removeAll { removed.ticks.contains($0.startTick) }
        regionLayout = layout
        regionBars = nil
    }

    @discardableResult
    mutating func splitRegion(at bar: Int) -> UUID? {
        guard (0...1024).contains(bar) else { return nil }
        return splitRegion(atTick: meter.tick(atBar: bar))
    }

    @discardableResult
    mutating func splitRegion(atTick split: Int) -> UUID? {
        var layout = regions
        guard let index = layout.firstIndex(where: { $0.startTick < split && split < $0.endTick }) else { return nil }
        if layout[index].loopPeriod != nil {
            makeLoopEditable(layout[index].id)
            layout = regions
        }
        var right = MIDIRegion(startTick: split, durationTicks: layout[index].endTick - split)
        right.isMuted = layout[index].isMuted
        layout[index].durationTicks = split - layout[index].startTick
        layout.insert(right, at: index + 1)
        let chased = MIDIControlPoint.clip(expandedControls, to: split..<(split + 1))
        controls += chased.map { MIDIControlPoint(tick: split, kind: $0.kind, value: $0.value) }
        var updated = notes
        for i in notes.indices {
            let note = notes[i]
            let end = note.startTick + note.durationTicks
            if layout[index].ticks.contains(note.startTick) && split < end {
                updated[i].durationTicks = split - note.startTick
                var continuation = note
                continuation.id = UUID()
                continuation.startTick = split
                continuation.durationTicks = end - split
                updated.append(continuation)
            }
        }
        notes = updated.sorted { $0.startTick < $1.startTick }
        regionLayout = layout
        return right.id
    }
}

extension MIDIComposition {
    func canTransfer(_ region: MIDIRegion, from source: Int, to destination: Int,
                     atTick start: Int, copy: Bool) -> Bool {
        guard tracks.indices.contains(source), tracks.indices.contains(destination),
              tracks[source].regions.contains(region), start >= 0, start <= endTick - region.durationTicks else {
            return false
        }
        let delta = start - region.startTick
        guard !tracks[source].notes.contains(where: {
            region.ticks.contains($0.startTick) && $0.startTick + $0.durationTicks + delta > endTick
        }) else { return false }
        let target = tracks[destination]
        if source != destination && target.isPlaceholder { return true }
        return target.canPlaceTicks(start..<(start + region.durationTicks),
                               excluding: source == destination && !copy ? region.id : nil, limit: bars)
    }

    @discardableResult
    mutating func transfer(_ region: MIDIRegion, from source: Int, to destination: Int,
                           at start: Int, copy: Bool) -> UUID? {
        guard (0..<bars).contains(start) else { return nil }
        return transfer(region, from: source, to: destination, atTick: meter.tick(atBar: start), copy: copy)
    }

    @discardableResult
    mutating func transfer(_ region: MIDIRegion, from source: Int, to destination: Int,
                           atTick start: Int, copy: Bool) -> UUID? {
        guard canTransfer(region, from: source, to: destination, atTick: start, copy: copy) else { return nil }
        if source == destination {
            return tracks[source].placeRegion(region.id, atTick: start, copy: copy, limit: bars)
        }
        var target = tracks[destination]
        var layout = target.isPlaceholder ? [] : target.regions
        var block = region
        if copy { block.id = UUID() }
        block.startTick = start
        layout.append(block)
        let expression = MIDIRegionControls(region, playback: tracks[source].expandedControls)
        target.placeControls([expression], delta: start - region.startTick)
        target.regionLayout = layout.sorted { $0.startTick < $1.startTick }
        let shifted = tracks[source].notes.compactMap { note -> MIDINote? in
            guard region.ticks.contains(note.startTick) else { return nil }
            var result = note
            if copy { result.id = UUID() }
            result.startTick += start - region.startTick
            return result
        }
        target.notes = (target.notes + shifted).sorted { $0.startTick < $1.startTick }
        if !copy { tracks[source].removeRegion(region.id) }
        tracks[destination] = target
        active = destination
        return block.id
    }
}

extension MIDITrack {
    var isPlaceholder: Bool { notes.isEmpty && controls.isEmpty && regionLayout == nil && regionBars == nil }
}

extension MIDITrack {
    func snappedSelection(from start: Double, to end: Double, step: Int) -> (id: UUID, ticks: Range<Int>)? {
        guard step > 0, start != end, max(start, end) > 0 else { return nil }
        func snapped(_ position: Double) -> Int {
            let tick = max(0, position * Double(step))
            let cell = meter.cell(at: Int(floor(tick + 1e-8)), step: step)
            let middle = Double(cell.lowerBound) + Double(cell.count) / 2
            return tick < middle ? cell.lowerBound : cell.upperBound
        }
        let first = snapped(start)
        let last = snapped(end)
        // At a shared edge the drag direction determines which region owns the selection.
        let rawStart = start * Double(step)
        let anchor: Int
        if first == last {
            anchor = end < start ? Int(ceil(rawStart - 1e-8)) - 1 : Int(floor(rawStart + 1e-8))
        } else {
            anchor = end < start ? first - 1 : first
        }
        guard let region = regions.first(where: { $0.ticks.contains(anchor) }) else { return nil }
        let range = first == last ? meter.cell(at: anchor, step: step) : min(first, last)..<max(first, last)
        let clipped = range.clamped(to: region.ticks)
        return clipped.isEmpty ? nil : (region.id, clipped)
    }
}

/// Only source events travel with a linked region. Chase the start and remember
/// the last audible pass so a paste can restore the destination's controller state.
struct MIDIRegionControls {
    let region: MIDIRegion
    let points: [MIDIControlPoint]
    let ending: [MIDIControlPoint.Kind: Int]

    init(_ region: MIDIRegion, playback: [MIDIControlPoint]) {
        self.region = region
        points = MIDIControlPoint.clip(playback, to: region.startTick..<region.sourceEnd)
        ending = MIDIControlPoint.state(playback, before: region.endTick)
    }
}

extension MIDIControlPoint {
    static func state(_ points: [Self], before tick: Int) -> [Kind: Int] {
        var state = [Kind: Int]()
        for point in points.reversed() where point.tick < tick && state[point.kind] == nil {
            state[point.kind] = point.value
            if state.count == Kind.allCases.count { break }
        }
        return state
    }
}

extension MIDITrack {
    mutating func moveControlResets(at oldTick: Int, to newTick: Int) {
        guard oldTick != newTick, !controls.isEmpty, !regions.contains(where: { $0.startTick == oldTick }) else { return }
        guard let block = regions.first(where: { $0.endTick == oldTick }) else { return }
        let initial = MIDIControlPoint.state(expandedControls, before: block.startTick)
        let existing = Set(controls.filter { $0.tick == newTick }.map(\.kind))
        controls = controls.compactMap { point in
            guard point.tick == oldTick, point.value == point.kind.neutral || point.value == initial[point.kind] else { return point }
            return existing.contains(point.kind) ? nil : MIDIControlPoint(tick: newTick, kind: point.kind, value: point.value)
        }
    }

    mutating func removeControls(in blocks: [MIDIRegion]) {
        guard !controls.isEmpty else { return }
        let starts = Set(regions.map(\.startTick))
        let playback = expandedControls
        let initial = Dictionary(uniqueKeysWithValues: blocks.filter { !starts.contains($0.endTick) }.map {
            ($0.endTick, MIDIControlPoint.state(playback, before: $0.startTick))
        })
        controls.removeAll { point in
            if let state = initial[point.tick], point.value == point.kind.neutral || point.value == state[point.kind] { return true }
            return blocks.contains { $0.ticks.contains(point.tick) }
        }
    }

    mutating func placeControls(_ slices: [MIDIRegionControls], delta: Int) {
        guard !controls.isEmpty || slices.contains(where: { !$0.points.isEmpty }) else { return }
        let destination = expandedControls
        var result = controls
        var prior: MIDIRegionControls?
        for slice in slices {
            let start = slice.region.startTick + delta
            let end = slice.region.endTick + delta
            let previous = prior?.region.endTick == slice.region.startTick
                ? prior?.ending ?? [:] : MIDIControlPoint.state(destination, before: start)
            prior = slice
            let restore = MIDIControlPoint.state(destination, before: end)
            result.removeAll { (start..<end).contains($0.tick) }
            for kind in MIDIControlPoint.Kind.allCases {
                if previous[kind, default: kind.neutral] != kind.neutral && !slice.points.contains(where: { $0.kind == kind && $0.tick == 0 }) {
                    result.append(MIDIControlPoint(tick: start, kind: kind, value: kind.neutral))
                }
                let value = restore[kind, default: kind.neutral]
                if slice.ending[kind, default: kind.neutral] != value && !destination.contains(where: { $0.tick == end && $0.kind == kind }) {
                    result.append(MIDIControlPoint(tick: end, kind: kind, value: value))
                }
            }
            result += slice.points.map { MIDIControlPoint(tick: start + $0.tick, kind: $0.kind, value: $0.value) }
        }
        controls = result
    }
}
