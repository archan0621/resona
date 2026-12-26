import Foundation

extension AudioStem {
    /// Split on the source sample clock. Moving a fragment changes its musical anchor,
    /// while gain and fade ranges continue to reference the original file.
    func arranged(_ slices: [SectionSlice], from old: MIDITempoMap, to new: MIDITempoMap) throws -> AudioStem? {
        guard !slices.isEmpty, !regions.isEmpty else { return nil }
        let limit = 1024 * MIDIMeter.maxBarTicks
        guard (1...768_000).contains(rate), (1...Int64(UInt32.max)).contains(frames) else {
            throw AudioStem.Failure.unsupported(name)
        }
        let source = AudioFrameGrid(rate: rate, tempoMap: old)
        let destination = AudioFrameGrid(rate: rate, tempoMap: new)
        let starts = try regions.map { region -> Int64 in
            guard (0..<limit).contains(region.startTick), region.firstFrame >= 0,
                  region.firstFrame < region.endFrame, region.endFrame <= frames,
                  region.envelope?.isValid(frames: frames) != false else { throw MIDIProject.Failure.invalid }
            return source.frame(at: region.startTick)
        }
        var owner = [Int: Int]()
        var parts = [AudioRegion]()
        var cursor = slices[0].start
        for slice in slices {
            guard !slice.source.isEmpty, slice.source.lowerBound >= 0, slice.source.upperBound <= limit,
                  slice.start == cursor, slice.start >= 0, slice.start <= limit - slice.source.count else {
                throw MIDIProject.Failure.invalid
            }
            cursor += slice.source.count
            let left = source.frame(at: slice.source.lowerBound)
            let right = source.frame(at: slice.source.upperBound)
            let stop = destination.frame(at: cursor)
            for (index, region) in regions.enumerated() {
                let origin = starts[index]
                let lower = max(origin, left)
                let upper = min(origin + region.visibleFrames, right)
                guard lower < upper else { continue }

                var part = region
                part.startTick = max(region.startTick, slice.source.lowerBound) + slice.delta
                part.firstFrame += lower - origin
                let available = stop - destination.frame(at: part.startTick)
                // Rounding absolute sample positions before subtraction can change
                // the length by one frame when a section moves to a new origin.
                guard available > 0, upper - lower <= available + 1 else { throw SectionFailure.audio }
                part.endFrame = part.firstFrame + min(upper - lower, available)

                // Keep the original ID on the earliest surviving source material,
                // preferring a stationary original over an earlier copy.
                if let previous = owner[index] {
                    let first = parts[previous].firstFrame
                    if part.firstFrame < first || (part.firstFrame == first && slice.delta == 0) {
                        parts[previous].id = UUID()
                        owner[index] = parts.count
                    } else {
                        part.id = UUID()
                    }
                } else {
                    owner[index] = parts.count
                }
                parts.append(part)
            }
        }
        guard !parts.isEmpty else { return nil }
        var result = self
        result.regions = parts
        return result
    }
}
