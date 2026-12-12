import Foundation

enum MIDITempoOperation: Equatable {
    case ramp(start: Int, end: Int, curve: MIDITempoCurve, continueTempo: Bool)
    case constant(Int)
    case average
    case scale(percent: Int)
}

extension MIDIComposition {
    @discardableResult
    mutating func applyTempo(_ operation: MIDITempoOperation, in range: Range<Int>) -> Bool {
        let start = range.lowerBound
        let end = range.upperBound
        guard start >= 0, end <= endTick, start < end else { return false }
        var replacement: [MIDITempoPoint]
        var continuing = false
        switch operation {
        case let .ramp(initial, final, curve, hold):
            guard (4...999).contains(initial), (4...999).contains(final), curve.isValid else { return false }
            continuing = hold && end < endTick
            let destination = continuing ? end : end - 1
            guard start < destination else { return false }
            replacement = [.init(tick: start, bpm: initial), .init(tick: destination, bpm: final, curve: curve)]
        case .constant(let bpm):
            guard (4...999).contains(bpm) else { return false }
            replacement = [.init(tick: start, bpm: bpm)]
        case .average:
            let elapsed = tempoMap.seconds(at: Double(end)) - tempoMap.seconds(at: Double(start))
            let quarters = Double(range.count) / Double(Self.ticksPerBeat)
            let duration = Int((elapsed * 1_000_000 / quarters).rounded())
            replacement = [.init(tick: start, microseconds: duration)]
        case .scale(let percent):
            guard percent > 0 else { return false }
            if percent == 100 { return true }
            replacement = tempoSlice(range)
            for index in replacement.indices {
                let bpm = replacement[index].exactBPM * Double(percent) / 100
                guard (4...999).contains(bpm) else { return false }
                replacement[index].microseconds = Int((60_000_000 / bpm).rounded())
            }
        }

        var points = tempoSlice(0..<start)
        points.append(contentsOf: replacement)
        if continuing {
            // Hold the new tempo up to the next authored point, even if that
            // point previously described a ramp starting inside the edit.
            if let index = tempoEvents.firstIndex(where: { $0.tick > end }) {
                var first = tempoEvents[index]
                first.curve = nil
                points.append(first)
                points.append(contentsOf: tempoEvents.dropFirst(index + 1))
            }
        } else {
            points.append(contentsOf: tempoSlice(end..<endTick))
        }

        let opening = points[0]
        var next = self
        next.bpm = opening.bpm
        if opening.microseconds == MIDITempoPoint(tick: 0, bpm: opening.bpm).microseconds {
            points.removeFirst()
        }
        next.tempoEvents = points
        return commitTempo(next)
    }

    /// Return absolute ticks, including the effective tempo at the left edge.
    /// Only ramps cut by a boundary need their sampled playback events.
    private func tempoSlice(_ range: Range<Int>) -> [MIDITempoPoint] {
        guard !range.isEmpty else { return [] }
        let lower = range.lowerBound
        let upper = range.upperBound
        var result = [MIDITempoPoint(tick: lower, microseconds: tempoMap.microseconds(at: lower))]
        var previous = 0
        for point in tempoEvents {
            if point.tick <= lower {
                previous = point.tick
                continue
            }
            var destination = point
            if point.curve != nil && (previous < lower || point.tick >= upper) {
                let first = max(previous, lower)
                for var sample in tempoMap.changes(in: first..<min(point.tick, upper)) {
                    sample.tick += first
                    result.append(sample)
                }
                destination.curve = nil
            }
            if point.tick >= upper { break }
            result.append(destination)
            previous = point.tick
        }
        return result
    }
}
