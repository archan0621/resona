import Foundation

extension MIDIComposition {
    /// Preserve complete transitions. Only ramps crossing an actual edit need
    /// to become the individual tempo changes used by the playback clock.
    func arrangedTempo(_ slices: [SectionSlice]) -> (bpm: Int, events: [MIDITempoPoint])? {
        let limit = endTick
        guard !slices.isEmpty, MIDITempoPoint.valid(tempoEvents, bpm: bpm, limit: limit) else { return nil }
        var runs = [Range<Int>]()
        var length = 0
        for slice in slices {
            let range = slice.source
            guard slice.start == length, !range.isEmpty, range.lowerBound >= 0, range.upperBound <= limit,
                  range.count <= 1024 * MIDIMeter.maxBarTicks - length else { return nil }
            if let last = runs.last, last.upperBound == range.lowerBound {
                runs[runs.count - 1] = last.lowerBound..<range.upperBound
            } else {
                runs.append(range)
            }
            length += range.count
        }

        var points = [MIDITempoPoint]()
        var start = 0
        for run in runs {
            let fragment = tempoSlice(run, after: points.last)
            let delta = start - run.lowerBound
            for var point in fragment {
                // The implicit opening tempo can be omitted on a repeated
                // section unless it anchors a ramp at the new boundary.
                if point.tick == 0, tempoEvents.first?.tick != 0,
                   points.last?.microseconds == point.microseconds, fragment.dropFirst().first?.curve == nil {
                    continue
                }
                point.tick += delta
                points.append(point)
            }
            start += run.count
        }

        guard let opening = points.first else { return nil }
        if opening.isCanonical { points.removeFirst() }
        guard MIDITempoPoint.valid(points, bpm: opening.bpm, limit: length) else { return nil }
        return (opening.bpm, points)
    }
}
