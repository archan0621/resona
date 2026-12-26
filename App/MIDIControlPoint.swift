import Foundation

struct MIDIControlPoint: Codable, Equatable, Sendable {
    enum Kind: Int, Codable, CaseIterable, Sendable {
        // Existing project values 0 and 1 remain stable. Other cases use the MIDI CC number.
        case bend = 0, modulation = 1, volume = 7, pan = 10, expression = 11, sustain = 64

        var neutral: Int {
            switch self {
            case .volume: 100
            case .pan: 64
            case .expression: 127
            case .bend, .modulation, .sustain: 0
            }
        }

        var range: ClosedRange<Int> {
            self == .bend ? -8192...8191 : 0...127
        }
    }

    var tick: Int
    var kind: Kind
    var value: Int

    static func precedes(_ a: Self, _ b: Self) -> Bool {
        (a.tick, a.kind.rawValue) < (b.tick, b.kind.rawValue)
    }

    // Keep the last write for a lane at a given tick, including explicit resets.
    static func ordered(_ points: [Self]) -> [Self] {
        var result = [Self]()
        for point in points.sorted(by: precedes) {
            if let last = result.last, last.kind == point.kind && last.tick == point.tick {
                result[result.count - 1] = point
            } else {
                result.append(point)
            }
        }
        return result
    }

    static func clip(_ points: [Self], to range: Range<Int>) -> [Self] {
        guard !range.isEmpty, !points.isEmpty else { return [] }
        var state = [Kind: Int]()
        var result = [Self]()
        for point in points {
            if point.tick >= range.upperBound { break }
            if point.tick < range.lowerBound {
                state[point.kind] = point.value
            } else {
                if point.tick == range.lowerBound { state[point.kind] = nil }
                result.append(Self(tick: point.tick - range.lowerBound, kind: point.kind, value: point.value))
            }
        }
        let initial = Kind.allCases.compactMap { kind -> Self? in
            // An explicit centered pan or channel volume still overrides the
            // destination instrument's initial state, including for selected exports.
            guard let value = state[kind], value != kind.neutral || kind.neutral != 0 else { return nil }
            return Self(tick: 0, kind: kind, value: value)
        }
        return initial.isEmpty ? result : ordered(initial + result)
    }
}

extension MIDITrack {
    var controls: [MIDIControlPoint] {
        get { controlEvents ?? [] }
        set { controlEvents = newValue.isEmpty ? nil : MIDIControlPoint.ordered(newValue) }
    }

    func validControls(limit: Int) -> Bool {
        guard (sourceChannel ?? 0) < 16 else { return false }
        guard let controlEvents else { return true }
        var previous: MIDIControlPoint?
        for point in controlEvents {
            guard (0...limit).contains(point.tick), point.kind.range.contains(point.value) else { return false }
            if let previous, !MIDIControlPoint.precedes(previous, point) { return false }
            previous = point
        }
        return true
    }

    func clippedControls(to range: Range<Int>) -> [MIDIControlPoint] {
        MIDIControlPoint.clip(playbackControls, to: range)
    }
}

extension MIDITake {
    mutating func seedExpression(_ expression: MIDIExpression, at tick: Int) {
        guard notes.isEmpty else { return }
        for kind in MIDIControlPoint.Kind.allCases where expression[kind] != kind.neutral {
            guard !controls.contains(where: { $0.kind == kind }) else { continue }
            receive(.control(kind, expression[kind]), at: tick)
        }
    }
}

extension MIDITrack {
    // Punch in on each touched lane independently. Restore the value that would
    // have been playing at the end of the take, including any overwritten points.
    mutating func overdub(_ take: MIDITake, until stop: Int) {
        let captured = take.snapshot(at: stop)
        if !captured.isEmpty { notes += captured }
        guard !take.controls.isEmpty else { return }
        let points = MIDIControlPoint.ordered(take.controls)
        let end = min(take.endTick, max(stop, (points.last?.tick ?? 0) + 1))
        let span = (points.first?.tick ?? 0)..<end
        for loop in loopedRegions where (loop.sourceEnd..<loop.endTick).overlaps(span) {
            makeLoopEditable(loop.id)
        }
        var merged = controls
        for kind in MIDIControlPoint.Kind.allCases {
            let lane = points.filter { $0.kind == kind }
            guard let first = lane.first, let last = lane.last else { continue }
            let restore = merged.last { $0.kind == kind && $0.tick <= end }
            merged.removeAll { $0.kind == kind && (first.tick..<end).contains($0.tick) }
            merged += lane
            if restore?.tick != end, (restore?.value ?? kind.neutral) != last.value {
                merged.append(MIDIControlPoint(tick: end, kind: kind, value: restore?.value ?? kind.neutral))
            }
        }
        controls = merged
    }
}

struct MIDIControlStroke {
    enum Mode { case pencil, ramp, erase }
    enum Curve: String, CaseIterable {
        case linear = "Linear", easeIn = "Ease In", easeOut = "Ease Out", smooth = "S-Curve"

        func progress(_ t: Double) -> Double {
            switch self {
            case .linear: t
            case .easeIn: t * t
            case .easeOut: t * (2 - t)
            case .smooth: t * t * (3 - 2 * t)
            }
        }
    }

    private let curve: Curve
    private let grid: Int?

    private let source: MIDITrack
    private let kind: MIDIControlPoint.Kind
    private let end: Int
    private let mode: Mode
    private var anchor: MIDIControlPoint?
    private var rampBase: MIDITrack
    private var previousRamp: ClosedRange<Int>?

    init(_ track: MIDITrack, kind: MIDIControlPoint.Kind, end: Int, mode: Mode,
         curve: Curve = .linear, grid: Int? = nil) {
        self.curve = mode == .ramp ? curve : .linear
        self.grid = mode == .ramp ? grid.flatMap { $0 > 0 ? $0 : nil } : nil
        self.source = track
        self.kind = kind
        self.end = end
        self.mode = mode
        rampBase = track
    }

    mutating func draw(_ track: inout MIDITrack, tick: Int, value: Int, tolerance: Int) {
        guard track.id == source.id, end > 0 else { return }
        var position = max(0, min(end - 1, tick))
        if let grid {
            let cell = source.meter.cell(at: position, step: grid)
            position = position - cell.lowerBound < cell.upperBound - position
                ? cell.lowerBound : min(end - 1, cell.upperBound)
        }
        let point = control(position, value)
        let start = anchor ?? point
        if anchor == nil || mode != .ramp { anchor = point }
        let padding = mode == .erase ? min(end, max(0, tolerance)) : 0
        let lower = max(0, min(start.tick, point.tick) - padding)
        let upper = min(end - 1, max(start.tick, point.tick) + padding)
        let range = lower...upper

        if mode == .ramp {
            restoreRamp(&track, replacing: range)
        }
        for block in track.loopedRegions {
            let repeats = block.sourceEnd..<block.endTick
            guard repeats.overlaps(lower..<(upper + 1)) else { continue }
            // A stroke starting in the source may already have changed it. Detach
            // from the original pass so earlier marks cannot bleed into later ones.
            let points = source.expandedControls.filter { $0.kind == kind && repeats.contains($0.tick) }
            if mode == .erase && !points.contains(where: { range.contains($0.tick) }) { continue }
            track.makeLoopEditable(block.id)
            track.controls = track.controls.filter { $0.kind != kind || !repeats.contains($0.tick) } + points
            if mode == .ramp { rampBase = track }
        }
        if mode == .ramp { previousRamp = range }
        var points = track.controls.filter { $0.kind != kind || !range.contains($0.tick) }
        if mode != .erase {
            appendLine(from: start, to: point, into: &points)
        }
        track.controls = points
    }

    private func control(_ tick: Int, _ value: Int) -> MIDIControlPoint {
        MIDIControlPoint(tick: tick, kind: kind, value: max(kind.range.lowerBound, min(kind.range.upperBound, value)))
    }

    private func appendLine(from a: MIDIControlPoint, to b: MIDIControlPoint, into points: inout [MIDIControlPoint]) {
        guard a.tick != b.tick else { points.append(b); return }
        // A curve has the same musical shape when drawn right to left.
        let reverse = a.tick > b.tick && (grid != nil || curve != .linear)
        let (start, finish) = reverse ? (b, a) : (a, b)
        let distance = finish.tick - start.tick
        let step = distance > 0 ? 8 : -8
        var tick = start.tick
        var previous: Int?
        while distance > 0 ? tick < finish.tick : tick > finish.tick {
            let fraction = Double(tick - start.tick) / Double(distance)
            let raw = Double(start.value) + Double(finish.value - start.value) * curve.progress(fraction)
            let value = Int(raw.rounded())
            // Long selections can span millions of ticks but only 128 distinct CC values.
            if mode == .pencil || abs(distance) <= 65536 || previous != value {
                points.append(control(tick, value))
                previous = value
            }
            if let grid {
                tick = source.meter.cell(at: tick, step: grid).upperBound
            } else {
                tick += step
            }
        }
        points.append(finish)
    }

    func filling(_ selection: Range<Int>, from: Int, to: Int) -> MIDITrack {
        guard mode == .ramp, end > 0 else { return source }
        let range = selection.clamped(to: 0..<end)
        guard range.count > 1 else { return source }
        var track = source
        for block in source.loopedRegions where (block.startTick..<block.endTick).overlaps(range) {
            track.makeLoopEditable(block.id)
        }
        let restore = track.controls.last { $0.kind == kind && $0.tick <= range.upperBound }
        var points = track.controls.filter { $0.kind != kind || !range.contains($0.tick) }
        let finish = control(range.upperBound - 1, to)
        appendLine(from: control(range.lowerBound, from), to: finish, into: &points)
        let after = restore?.value ?? kind.neutral
        if restore?.tick != range.upperBound && after != finish.value {
            points.append(control(range.upperBound, after))
        }
        track.controls = points
        return track
    }

    private mutating func restoreRamp(_ track: inout MIDITrack, replacing range: ClosedRange<Int>) {
        guard let previousRamp else { return }
        let restore = rampBase.controls.filter { $0.kind == kind && previousRamp.contains($0.tick) }
        track.controls = track.controls.filter { $0.kind != kind || !previousRamp.contains($0.tick) } + restore

        // Retracting a line out of a repeated pass should restore its link. Avoid
        // rewinding project changes made while the user held the pointer down.
        guard source.loopedRegions.contains(where: { block in
            let repeats = block.sourceEnd...(block.endTick - 1)
            return repeats.overlaps(previousRamp) && !repeats.overlaps(range)
        }), track.regionLayout == rampBase.regionLayout, track.notes == rampBase.notes,
            track.controls == rampBase.controls else { return }
        track.regionLayout = source.regionLayout
        track.notes = source.notes
        track.controls = source.controls
        track.accompaniment = source.accompaniment
        track.performance = source.performance
        rampBase = source
    }
}
