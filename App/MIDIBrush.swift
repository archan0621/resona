import Foundation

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

    init?(_ notes: [MIDINote], step: Int) {
        guard step > 0, let first = notes.map(\.startTick).min(),
              let root = notes.filter({ $0.startTick == first }).map(\.pitch).min() else { return nil }
        self.step = step
        var groups = [Int: [Tone]]()
        var span = 1
        for note in notes {
            let cell = (note.startTick - first + step / 2) / step
            groups[cell, default: []].append(Tone(offset: note.pitch - root, length: note.durationTicks,
                                                  velocity: note.velocity))
            span = max(span, cell + (note.durationTicks + step - 1) / step)
        }
        count = span
        cells = groups
    }
}

struct MIDIBrush {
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
        let limit = song.bars * MIDIComposition.ticksPerBar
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
        origin = tick / timing.step
        last = origin
        root = pitch
        lastPitch = pitch
    }

    private func gridTick(_ index: Int) -> Int {
        let tick = index * timing.step
        return timing.nearest(tick, within: 0...(tick + timing.step))
    }

    // Fill every crossed division even when pointer events arrive several beats apart.
    @discardableResult
    mutating func paint(_ song: inout MIDIComposition, tick: Int, pitch: Int, shift: Bool) -> [MIDINote] {
        guard song.current.id == track else { return [] }
        locked = locked || shift
        let step = timing.step
        let cell = min(bounds.upperBound - 1, max(bounds.lowerBound, tick)) / step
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
                let length = pattern.map { max(1, (tone.length * step + $0.step / 2) / $0.step) } ?? tone.length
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
