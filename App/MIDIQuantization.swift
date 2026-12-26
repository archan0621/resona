import Foundation

enum PitchScale: String, CaseIterable {
    case major = "Major", minor = "Natural Minor", harmonic = "Harmonic Minor", melodic = "Melodic Minor"
    case dorian = "Dorian", phrygian = "Phrygian", lydian = "Lydian", mixolydian = "Mixolydian", locrian = "Locrian"
    case pentatonic = "Major Pentatonic", minorPentatonic = "Minor Pentatonic", blues = "Blues"
    case whole = "Whole Tone", diminished = "Diminished", chromatic = "Chromatic"

    var intervals: [Int] {
        switch self {
        case .major: [0, 2, 4, 5, 7, 9, 11]
        case .minor: [0, 2, 3, 5, 7, 8, 10]
        case .harmonic: [0, 2, 3, 5, 7, 8, 11]
        case .melodic: [0, 2, 3, 5, 7, 9, 11]
        case .dorian: [0, 2, 3, 5, 7, 9, 10]
        case .phrygian: [0, 1, 3, 5, 7, 8, 10]
        case .lydian: [0, 2, 4, 6, 7, 9, 11]
        case .mixolydian: [0, 2, 4, 5, 7, 9, 10]
        case .locrian: [0, 1, 3, 5, 6, 8, 10]
        case .pentatonic: [0, 2, 4, 7, 9]
        case .minorPentatonic: [0, 3, 5, 7, 10]
        case .blues: [0, 3, 5, 6, 7, 10]
        case .whole: [0, 2, 4, 6, 8, 10]
        case .diminished: [0, 2, 3, 5, 6, 8, 9, 11]
        case .chromatic: Array(0..<12)
        }
    }
}

struct ScaleQuantizer {
    static let roots = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
    var root = 0
    var scale = PitchScale.major
    var preferUp = true

    func contains(_ pitch: Int) -> Bool {
        scale.intervals.contains((pitch + 12 - root) % 12)
    }

    func nearest(_ pitch: Int) -> Int {
        if contains(pitch) { return pitch }
        for distance in 1...12 {
            let delta = preferUp ? distance : -distance
            for target in [pitch + delta, pitch - delta] where (0...127).contains(target) && contains(target) {
                return target
            }
        }
        return pitch
    }
}

struct TimeQuantizer {
    var step: Int
    var strength = 100
    var swing = 50

    func nearest(_ tick: Int, within bounds: ClosedRange<Int>, meter: MIDIMeter = .common) -> Int {
        guard step > 0, step <= MIDIComposition.ticksPerBeat * 4 else { return tick }
        // Restart swing at each downbeat. A partial pair ends on the next bar line.
        let bar = meter.range(ofBar: meter.bar(at: tick))
        let barStart = bar.lowerBound
        let pair = 2 * step
        let start = barStart + (tick - barStart) / pair * pair
        let end = min(start + pair, bar.upperBound)
        let offbeat = Int((Double(pair * min(75, max(0, swing))) / 100).rounded())
        let candidates = [start, min(start + offbeat, end), end].filter(bounds.contains)
        guard let target = candidates.min(by: {
            let a = abs($0 - tick), b = abs($1 - tick)
            return a == b ? $0 > $1 : a < b
        }) else { return tick }
        let amount = Double(min(100, max(0, strength))) / 100
        return tick + Int((Double(target - tick) * amount).rounded())
    }
}

enum NoteCorrection {
    case groove(MIDIGroove, Int, Bool)
    case pitch(ScaleQuantizer?), time(TimeQuantizer?), trim(NoteTrim)
}

struct QuantizeSelection {
    let notes: Set<UUID>
    let time: Range<Int>?
    let regions: Set<RegionKey>

    init(notes: Set<UUID> = [], time: Range<Int>? = nil, regions: Set<RegionKey> = []) {
        self.notes = notes
        self.time = notes.isEmpty ? time : nil
        self.regions = notes.isEmpty && time == nil ? regions : []
    }
}

extension MIDIComposition {
    /// Time selections modify attacks within the selection. A partial repeat must
    /// become independent first so other iterations retain their original sound.
    @discardableResult
    mutating func correct(_ correction: NoteCorrection, selection: QuantizeSelection, across: Bool = false) -> Int {
        var count = 0
        for index in tracks.indices {
            var part = tracks[index]
            if case .pitch = correction, part.drums { continue }
            if selection.regions.isEmpty {
                guard index == active || (across && !selection.notes.isEmpty) else { continue }
            } else if !selection.regions.contains(where: { $0.track == part.id }) { continue }
            if let time = selection.time {
                for block in part.loopedRegions where time.overlaps(block.ticks) && time.clamped(to: block.ticks) != block.ticks {
                    part.makeLoopEditable(block.id)
                }
            }
            let layout = part.regions
            var events = part.notes
            var changed = 0
            let neighbors: [UUID: Int]
            if case let .trim(trim) = correction {
                neighbors = trim.neighbors(in: events, selection: selection)
            } else { neighbors = [:] }
            for i in events.indices {
                let event = events[i]
                guard let block = layout.first(where: { $0.ticks.contains(event.startTick) }) else { continue }
                if let time = selection.time {
                    guard time.contains(event.startTick) else { continue }
                } else if !selection.regions.isEmpty {
                    guard selection.regions.contains(RegionKey(track: part.id, region: block.id)) else { continue }
                } else if !selection.notes.contains(event.id) { continue }
                switch correction {
                case .trim(let trim):
                    let start = max(block.startTick, selection.time?.lowerBound ?? 0)
                    let end = min(block.sourceEnd, selection.time?.upperBound ?? block.sourceEnd)
                    guard start < end else { continue }
                    let next = neighbors[event.id].flatMap { $0 < block.sourceEnd ? $0 : nil }
                    let result = trim.apply(to: event, next: next, bounds: start..<end)
                    guard result != event else { continue }
                    events[i] = result
                case .pitch(let scale):
                    let source = event.originalPitch ?? event.pitch
                    let target = scale?.nearest(source) ?? source
                    guard target != event.pitch else { continue }
                    events[i].pitch = target
                    events[i].originalPitch = target == source ? nil : source
                case .groove(let template, let amount, let dynamics):
                    let lower = max(block.startTick, selection.time?.lowerBound ?? 0)
                    let upper = min(block.sourceEnd - event.durationTicks, (selection.time?.upperBound ?? block.sourceEnd) - 1)
                    guard lower <= upper else { continue }
                    let result = template.apply(event, meter: meter, bounds: lower...upper, strength: amount, dynamics: dynamics)
                    guard result != event else { continue }
                    events[i] = result
                case .time(let grid):
                    let lower = max(block.startTick, selection.time?.lowerBound ?? 0)
                    let upper = min(block.sourceEnd - event.durationTicks, (selection.time?.upperBound ?? block.sourceEnd) - 1)
                    guard lower <= upper else { continue }
                    let source = event.originalTick ?? event.startTick
                    guard (lower...upper).contains(source) else { continue }
                    let target = grid?.nearest(source, within: lower...upper, meter: meter) ?? source
                    guard target != event.startTick else { continue }
                    events[i].startTick = target
                    events[i].originalTick = target == source ? nil : source
                }
                changed += 1
            }
            if changed > 0 {
                part.notes = events
                tracks[index] = part
                count += changed
            }
        }
        return count
    }
}
