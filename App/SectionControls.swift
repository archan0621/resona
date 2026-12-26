import Foundation

extension MIDITrack {
    /// Rebuild the editable lanes from half-open source slices. Playback state
    /// is separate from stored input: muted events must survive the edit but
    /// must never become the chased value of a later, audible section.
    func arrangedControls(_ slices: [SectionSlice]) -> [MIDIControlPoint] {
        let raw = controls
        guard !raw.isEmpty, !slices.isEmpty else { return [] }
        let loops = loopedRegions
        let muted = regionLayout?.filter(\.isMuted) ?? []
        let expanded = expandedControls
        let audible = muted.isEmpty ? expanded : playbackControls

        // A chase inside a muted region would itself be silenced. Defer it
        // until the first tick in this slice that actually reaches playback.
        let joins = slices.map { slice in
            var tick = slice.source.lowerBound
            for block in muted where block.ticks.contains(tick) {
                tick = min(block.endTick, slice.source.upperBound)
            }
            return tick
        }
        let cuts = Set(joins + slices.map { $0.source.upperBound })
        var snapshots = [Int: [MIDIControlPoint.Kind: Int]]()
        var state = [MIDIControlPoint.Kind: Int]()
        var cursor = 0
        for cut in cuts.sorted() {
            while cursor < audible.count && audible[cursor].tick < cut {
                let event = audible[cursor]
                state[event.kind] = event.value
                cursor += 1
            }
            snapshots[cut] = state
        }

        var output = [MIDIControlPoint]()
        var carried = [MIDIControlPoint.Kind: Int]()
        for (slice, join) in zip(slices, joins) {
            let range = slice.source
            guard !range.isEmpty else { continue }
            if join < range.upperBound {
                let desired = snapshots[join] ?? [:]
                for kind in MIDIControlPoint.Kind.allCases {
                    let value = desired[kind] ?? kind.neutral
                    // An explicit default volume, pan or expression can override
                    // a patch default even if this is the first event in a lane.
                    let initial = carried[kind] == nil && desired[kind] != nil && kind.neutral != 0
                    if initial || (carried[kind] ?? kind.neutral) != value {
                        output.append(.init(tick: join + slice.delta, kind: kind, value: value))
                    }
                }
                carried = snapshots[range.upperBound] ?? [:]
            }

            // Only a loop straddling the left cut loses its source. All other
            // surviving loops regenerate their own repeats on playback.
            var start = range.lowerBound
            if let loop = loops.first(where: { $0.startTick < start && start < $0.endTick }) {
                let end = min(loop.endTick, range.upperBound)
                expanded.appendSection(start..<end, delta: slice.delta, to: &output)
                start = end
            }
            raw.appendSection(start..<range.upperBound, delta: slice.delta, to: &output)
        }

        // A project can store a final pedal release at the exclusive end tick.
        if let last = slices.last, let end = last.projectEnd, end == last.source.upperBound {
            raw.appendSection(end..<(end + 1), delta: last.delta, to: &output)
        }
        // Actual attacks were appended after chase points, so they win any tie.
        return MIDIControlPoint.ordered(output)
    }
}

private extension Array where Element == MIDIControlPoint {
    func appendSection(_ range: Range<Int>, delta: Int, to result: inout [MIDIControlPoint]) {
        guard !range.isEmpty else { return }
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if self[mid].tick < range.lowerBound { low = mid + 1 } else { high = mid }
        }
        while low < count && self[low].tick < range.upperBound {
            var point = self[low]
            point.tick += delta
            result.append(point)
            low += 1
        }
    }
}
