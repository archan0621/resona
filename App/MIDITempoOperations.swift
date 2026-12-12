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
            let point = MIDITempoPoint(tick: start, bpm: bpm)
            if constantTempo(in: range) == point.microseconds { return true }
            replacement = [point]
        case .average:
            if constantTempo(in: range) != nil { return true }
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
            let index = tempoIndex(after: end)
            if index < tempoEvents.count {
                var first = tempoEvents[index]
                first.curve = nil
                points.append(first)
                points.append(contentsOf: tempoEvents.dropFirst(index + 1))
            }
        } else {
            points.append(contentsOf: tempoSlice(end..<endTick, after: replacement.last))
        }

        let opening = points[0]
        var next = self
        next.bpm = opening.bpm
        if opening.isCanonical { points.removeFirst() }
        next.tempoEvents = points
        return commitTempo(next)
    }

    private func tempoIndex(after tick: Int) -> Int {
        var low = 0
        var high = tempoEvents.count
        while low < high {
            let mid = (low + high) / 2
            if tempoEvents[mid].tick <= tick { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Curves are monotone between authored points. Checking their endpoints
    /// also covers a range contained in a single sample of a much longer ramp.
    private func constantTempo(in range: Range<Int>) -> Int? {
        let value = tempoMap.microseconds(at: range.lowerBound)
        guard value == tempoMap.microseconds(at: range.upperBound - 1) else { return nil }
        for point in tempoEvents[tempoIndex(after: range.lowerBound)...] {
            if point.tick >= range.upperBound { break }
            if point.microseconds != value { return nil }
        }
        return value
    }

    /// Return absolute ticks. Preserve authored anchors even when their tempo
    /// matches the preceding section, but avoid inserting redundant resets.
    /// Only ramps cut by a boundary need their sampled playback events.
    private func tempoSlice(_ range: Range<Int>, after preceding: MIDITempoPoint? = nil) -> [MIDITempoPoint] {
        guard !range.isEmpty else { return [] }
        let lower = range.lowerBound
        let upper = range.upperBound
        let index = tempoIndex(after: lower)
        var previous = index > 0 ? tempoEvents[index - 1].tick : 0
        let opening = tempoMap.microseconds(at: lower)
        var result = [MIDITempoPoint]()
        if previous == lower || opening != preceding?.microseconds {
            result.append(.init(tick: lower, microseconds: opening))
        }
        for point in tempoEvents[index...] {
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
