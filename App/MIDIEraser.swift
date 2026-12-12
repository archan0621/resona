import Foundation

/// One stroke sees the original stacking order. Scrubbing back over an visited
/// note cannot accidentally drill through to an instrument underneath it.
struct MIDINoteStroke {
    enum Action { case erase, mute }
    let action: Action
    private var muteValue: Bool?
    private var muted = Set<Target>()
    private struct Target: Hashable {
        let track: UUID
        let note: UUID
    }

    private struct Span {
        let ticks: Range<Int>
        let target: Target
    }

    private struct Point {
        let tick: Int
        let pitch: Double
    }

    private var rows = [Int: [Span]]()
    private var selected = Set<Target>()
    private var visited = Set<Target>()
    private var previous: Point?
    private var repeats = [Target: UUID]()
    private var copyIDs = [Target: [UUID]]()

    init(_ song: MIDIComposition, scope: RollScope, selection: Set<UUID>, action: Action = .erase) {
        self.action = action
        for layer in scope.layers(in: song) {
            let loops = layer.blocks.filter { $0.loopPeriod != nil }
            for note in layer.notes {
                let source = Target(track: layer.track, note: note.id)
                if selection.contains(note.id) { selected.insert(source) }
                if let loop = loops.first(where: { $0.ticks.contains(note.startTick) }) {
                    let events = loop.repeats(of: note)
                    copyIDs[source] = events.map(\.id)
                    for event in events {
                        let target = Target(track: layer.track, note: event.id)
                        repeats[target] = loop.id
                        add(event, target: target)
                    }
                }
                add(note, target: source)
            }
        }
        rows = rows.mapValues(Self.visible)
    }

    private mutating func add(_ note: MIDINote, target: Target) {
        if note.isMuted { muted.insert(target) }
        let ticks = note.startTick..<(note.startTick + note.durationTicks)
        rows[note.pitch, default: []].append(Span(ticks: ticks, target: target))
    }

    // Sweep in time, retaining only the last drawn note at each interval.
    private static func visible(_ spans: [Span]) -> [Span] {
        var edges = [(tick: Int, index: Int, start: Bool)]()
        for (index, span) in spans.enumerated() {
            edges.append((span.ticks.lowerBound, index, true))
            edges.append((span.ticks.upperBound, index, false))
        }
        var result = [Span]()
        var active = IndexSet()
        var start = 0
        for edge in edges.sorted(by: { $0.tick < $1.tick }) {
            if edge.tick > start, let index = active.last {
                result.append(Span(ticks: start..<edge.tick, target: spans[index].target))
            }
            if edge.start { active.insert(edge.index) } else { active.remove(edge.index) }
            start = edge.tick
        }
        return result
    }

    // Clip the pointer segment to each crossed pitch row. Search only spans
    // intersecting that row's portion of the segment, including short attacks.
    private func hits(from a: Point, to b: Point) -> Set<Target> {
        let low = max(0, Int(ceil(min(a.pitch, b.pitch) - 0.5)))
        let high = min(127, Int(ceil(max(a.pitch, b.pitch) - 0.5)))
        guard low <= high else { return [] }
        var result = Set<Target>()
        for pitch in low...high {
            guard let spans = rows[pitch] else { continue }
            let dy = b.pitch - a.pitch
            let dx = Double(b.tick - a.tick)
            func x(_ y: Double) -> Double {
                Double(a.tick) + dx * min(1, max(0, (y - a.pitch) / dy))
            }
            let x0 = dy == 0 ? Double(a.tick) : x(Double(pitch) - 0.5)
            let x1 = dy == 0 ? Double(b.tick) : x(Double(pitch) + 0.5)
            let left = min(x0, x1)
            let right = max(x0, x1)
            var lo = 0
            var hi = spans.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if Double(spans[mid].ticks.upperBound) <= left { lo = mid + 1 } else { hi = mid }
            }
            for span in spans[lo...] {
                let start = Double(span.ticks.lowerBound)
                if start > right { break }
                // A diagonal grazing only the corner of an adjacent note misses it.
                if start == right, right > left, right != Double(b.tick), right != Double(a.tick) { continue }
                result.insert(span.target)
            }
        }
        return result
    }

    @discardableResult
    mutating func apply(_ song: inout MIDIComposition, tick: Int, pitch: Double) -> Set<UUID> {
        let point = Point(tick: tick, pitch: pitch)
        var targets = hits(from: previous ?? point, to: point)
        if previous == nil && !targets.isDisjoint(with: selected) { targets = selected }
        previous = point
        targets.subtract(visited)
        guard !targets.isEmpty else { return [] }
        // The first hit decides the direction for the entire stroke. A mixed
        // selection becomes muted, and scrubbing backwards never toggles twice.
        if action == .mute && muteValue == nil { muteValue = !targets.isSubset(of: muted) }
        visited.formUnion(targets)
        var changedIDs = Set<UUID>()
        for (track, group) in Dictionary(grouping: targets, by: \.track) {
            guard let index = song.tracks.firstIndex(where: { $0.id == track }) else { continue }
            var part = song.tracks[index]
            let ids = Set(group.map(\.note))
            let loops = Set(group.compactMap { repeats[$0] })
            for block in part.loopedRegions where loops.contains(block.id) {
                // Use the snapshot IDs so later passes can erase other repetitions.
                let expanded = part.notes.flatMap { event -> [MIDINote] in
                    guard block.ticks.contains(event.startTick) else { return [] }
                    var notes = block.repeats(of: event)
                    if let original = copyIDs[Target(track: track, note: event.id)] {
                        for (i, id) in zip(notes.indices, original) { notes[i].id = id }
                    }
                    return notes
                }
                guard expanded.contains(where: { ids.contains($0.id) }),
                      let position = part.regionLayout?.firstIndex(where: { $0.id == block.id }) else { continue }
                let points = part.expandedControls.filter { (block.sourceEnd..<block.endTick).contains($0.tick) }
                part.controls += points
                part.regionLayout?[position].loopPeriod = nil
                part.notes = (part.notes + expanded).sorted { $0.startTick < $1.startTick }
            }
            let affected = ids.intersection(part.notes.map(\.id))
            guard !affected.isEmpty else { continue }
            if let muteValue {
                part.notes = part.notes.map { note in
                    guard affected.contains(note.id) else { return note }
                    var changed = note
                    changed.isMuted = muteValue
                    return changed
                }
            } else {
                part.notes.removeAll { affected.contains($0.id) }
            }
            song.tracks[index] = part
            changedIDs.formUnion(affected)
        }
        return changedIDs
    }
}
