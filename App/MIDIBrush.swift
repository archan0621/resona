import Foundation

/// Give a partial final division one index so brush strokes and pattern rests
/// can cross the bar line in either direction without skipping a downbeat.
private struct BrushGrid {
    let meter: MIDIMeter
    let step: Int
    // Prefix counts cover only bars before the final signature change. The
    // constant tail also supports pattern gates extending beyond the project.
    private let starts: [Int]
    private let tailCount: Int

    init(meter: MIDIMeter, step: Int) {
        self.meter = meter
        self.step = step
        let tail = meter.changes.last?.tick ?? 0
        var offsets = [0]
        for bar in 0..<meter.bar(at: tail) {
            let cells = (meter.range(ofBar: bar).count - 1) / step + 1
            offsets.append(offsets[bar] + cells)
        }
        starts = offsets
        tailCount = (meter.at(tail).barTicks - 1) / step + 1
    }

    private func firstCell(_ bar: Int) -> Int {
        let last = starts.count - 1
        return bar < last ? starts[bar] : starts[last] + (bar - last) * tailCount
    }

    func index(at tick: Int) -> Int {
        let bar = meter.bar(at: tick)
        return firstCell(bar) + (tick - meter.tick(atBar: bar)) / step
    }

    func cell(_ index: Int) -> Range<Int> {
        var bar = 0
        var high = starts.count
        while high - bar > 1 {
            let mid = (bar + high) / 2
            if starts[mid] <= index { bar = mid } else { high = mid }
        }
        if bar == starts.count - 1 { bar += (index - starts[bar]) / tailCount }
        let start = meter.tick(atBar: bar) + (index - firstCell(bar)) * step
        return meter.cell(at: start, step: step)
    }

    // Keep gates as fractions of cells, including the short cell on either grid.
    func patternTick(_ tick: Int) -> Int {
        let range = meter.cell(at: tick, step: step)
        return index(at: tick) * step + ((tick - range.lowerBound) * step + range.count / 2) / range.count
    }

    func duration(from index: Int, length: Int) -> Int {
        let end = cell(index + length / step)
        let fraction = (length % step * end.count + step / 2) / step
        return max(1, end.lowerBound + fraction - cell(index).lowerBound)
    }
}

/// A pattern stores relative pitch, attack and gate in units of the defining grid.
struct MIDIBrushPattern {
    struct Tone {
        let offset: Int
        let length: Int
        let velocity: Int
    }

    let step: Int
    let count: Int
    let cells: [Int: [Tone]]

    init?(_ notes: [MIDINote], step: Int, meter: MIDIMeter = .common) {
        guard step > 0, let first = notes.map(\.startTick).min(), first >= 0,
              let root = notes.filter({ $0.startTick == first }).map(\.pitch).min() else { return nil }
        self.step = step
        let grid = BrushGrid(meter: meter, step: step)
        let origin = grid.patternTick(first)
        var groups = [Int: [Tone]]()
        var span = 1
        for note in notes {
            let start = grid.patternTick(note.startTick)
            let cell = (start - origin + step / 2) / step
            let length = grid.patternTick(note.startTick + note.durationTicks) - start
            groups[cell, default: []].append(Tone(offset: note.pitch - root, length: length,
                                                  velocity: note.velocity))
            span = max(span, cell + (length + step - 1) / step)
        }
        count = span
        cells = groups
    }
}

struct MIDIBrush {
    private let grid: BrushGrid
    private let track: UUID
    private let bounds: Range<Int>
    private let timing: TimeQuantizer
    private let scale: ScaleQuantizer?
    private let pattern: MIDIBrushPattern?
    private let origin: Int
    private let root: Int
    private var last: Int
    private var lastPitch: Int
    private var locked = false
    private var visited = Set<Int>()
    private(set) var ids = Set<UUID>()

    init?(_ song: MIDIComposition, scope: RollScope, tick: Int, pitch: Int,
          timing: TimeQuantizer, scale: ScaleQuantizer?, pattern: MIDIBrushPattern?) {
        let part = song.current
        let limit = song.endTick
        guard (0..<limit).contains(tick), timing.step > 0 else { return nil }
        track = part.id
        if case .regions(let keys) = scope {
            guard let block = part.regions.first(where: { $0.ticks.contains(tick) }),
                  keys.contains(RegionKey(track: part.id, region: block.id)) else { return nil }
            bounds = block.ticks.clamped(to: 0..<limit)
        } else {
            bounds = 0..<limit
        }
        self.timing = timing
        self.pattern = pattern
        self.scale = part.drums ? nil : scale
        grid = BrushGrid(meter: song.meter, step: timing.step)
        origin = grid.index(at: tick)
        last = origin
        root = pitch
        lastPitch = pitch
    }

    private func gridTick(_ index: Int) -> Int {
        let cell = grid.cell(index)
        // A swing offset can exceed the final division. Keep that attack in its own bar.
        let earliest = max(0, cell.lowerBound - timing.step + 1)
        return timing.nearest(cell.lowerBound, within: earliest...(cell.upperBound - 1), meter: grid.meter)
    }

    // Fill every crossed division even when pointer events arrive several beats apart.
    @discardableResult
    mutating func paint(_ song: inout MIDIComposition, tick: Int, pitch: Int, shift: Bool) -> [MIDINote] {
        guard song.current.id == track else { return [] }
        locked = locked || shift
        let step = timing.step
        let cell = grid.index(at: min(bounds.upperBound - 1, max(bounds.lowerBound, tick)))
        let distance = abs(cell - last)
        let target = locked ? root : pitch
        defer { last = cell; lastPitch = target }
        guard distance > 0 || !visited.contains(cell) else { return [] }
        var part = song.current
        var occupied = Set(part.notes.map { $0.startTick * 128 + $0.pitch })
        var added = [MIDINote]()
        for offset in 0...distance {
            let index = last + (cell < last ? -offset : offset)
            guard visited.insert(index).inserted else { continue }
            let start = max(bounds.lowerBound, gridTick(index))
            guard start < bounds.upperBound else { continue }
            let next = gridTick(index + 1)
            let base = locked ? root : lastPitch + Int((Double(target - lastPitch) * Double(offset) / Double(max(1, distance))).rounded())
            let tones: [MIDIBrushPattern.Tone]
            if let pattern {
                let phase = (index - origin) % pattern.count
                tones = pattern.cells[phase < 0 ? phase + pattern.count : phase] ?? []
            } else {
                tones = [.init(offset: 0, length: max(1, next - start), velocity: 96)]
            }
            guard !tones.isEmpty else { continue }
            let block = part.regions.first { $0.ticks.contains(start) }
            let limit = min(bounds.upperBound, block?.endTick ?? part.regions.first { $0.startTick > start }?.startTick ?? bounds.upperBound)
            for tone in tones {
                let raw = base + tone.offset
                guard (0...127).contains(raw) else { continue }
                let key = scale?.nearest(raw) ?? raw
                if let block, let period = block.loopPeriod, start >= block.sourceEnd {
                    let source = block.startTick + (start - block.startTick) % period
                    if occupied.contains(source * 128 + key) { continue }
                }
                guard occupied.insert(start * 128 + key).inserted else { continue }
                let length = pattern.map {
                    grid.duration(from: index, length: (tone.length * step + $0.step / 2) / $0.step)
                } ?? tone.length
                let note = MIDINote(pitch: key, startTick: start, durationTicks: min(limit - start, length),
                                    velocity: tone.velocity)
                added.append(note)
                ids.insert(note.id)
            }
        }
        if !added.isEmpty {
            part.notes.append(contentsOf: added)
            song.current = part
        }
        return added
    }
}
