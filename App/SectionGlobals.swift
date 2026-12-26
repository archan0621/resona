import Foundation

extension MIDIComposition {
    func arrangedMeter(_ slices: [SectionSlice]) -> MIDIMeter? {
        let explicit = Set(meter.changes.map(\.tick))
        var opening: MIDIMeter?
        var previous: MIDIMeter?
        var partial = false
        var changes = [MIDIMeterChange]()
        var destination = 0
        var count = 0
        for slice in slices {
            let source = slice.source
            guard slice.start == destination, !source.isEmpty,
                  source.lowerBound >= 0, source.upperBound <= endTick else { return nil }
            let first = meter.bar(at: source.lowerBound)
            let after = meter.bar(at: source.upperBound)
            guard meter.tick(atBar: first) == source.lowerBound,
                  meter.tick(atBar: after) == source.upperBound,
                  count + (after - first) <= 1024 else { return nil }
            for bar in first..<after {
                let range = meter.range(ofBar: bar)
                let signature = meter.at(range.lowerBound)
                if opening == nil {
                    opening = signature
                } else if partial || previous != signature || explicit.contains(range.lowerBound) {
                    // Even an identical signature closes a shortened preceding bar.
                    changes.append(MIDIMeterChange(tick: destination, meter: signature))
                }
                previous = signature
                partial = range.count < signature.barTicks
                destination += range.count
                count += 1
            }
        }
        // A shortened final bar needs a later signature event, which the
        // project format cannot store at its exclusive end.
        guard let opening, !partial else { return nil }
        return MIDIMeter(opening.numerator, opening.denominator, changes: changes)
    }

    func arrangedKeys(_ slices: [SectionSlice]) -> [KeyChange] {
        var result = [KeyChange]()
        for slice in slices where !slice.source.isEmpty {
            let first = sectionIndex(keyChanges) { $0.tick < slice.source.lowerBound }
            // An explicit downbeat change travels with its bar. Otherwise recover
            // the key in force, leaving an originally unkeyed opening unspecified.
            if first > 0, first == keyChanges.count || keyChanges[first].tick != slice.source.lowerBound {
                let inherited = keyChanges[first - 1].key
                if result.last?.key != inherited {
                    result.append(KeyChange(tick: slice.start, key: inherited))
                }
            }
            for item in keyChanges[first...] {
                guard item.tick < slice.source.upperBound else { break }
                result.append(KeyChange(tick: item.tick + slice.delta, key: item.key))
            }
        }
        return result
    }

    func arrangedChords(_ slices: [SectionSlice]) -> [ChordBlock] {
        var result = [ChordBlock]()
        var owner = [UUID: (index: Int, source: Int)]()
        var lastSource: (id: UUID, end: Int)?
        for slice in slices where !slice.source.isEmpty {
            let first = sectionIndex(chords) { $0.endTick <= slice.source.lowerBound }
            for block in chords[first...] {
                guard block.startTick < slice.source.upperBound else { break }
                let overlap = block.ticks.clamped(to: slice.source)
                let start = overlap.lowerBound + slice.delta
                if lastSource?.id == block.id, lastSource?.end == overlap.lowerBound,
                   result.last?.endTick == start {
                    // Preserve a single chord when neighboring slices remain adjacent.
                    result[result.count - 1].durationTicks += overlap.count
                } else {
                    var fragment = block
                    // Preserve identity on the earliest surviving source material,
                    // even when its tail moves ahead of its original attack.
                    if let old = owner[block.id], old.source <= overlap.lowerBound {
                        fragment.id = UUID()
                    } else {
                        if let old = owner[block.id] { result[old.index].id = UUID() }
                        owner[block.id] = (result.count, overlap.lowerBound)
                    }
                    fragment.startTick = start
                    fragment.durationTicks = overlap.count
                    result.append(fragment)
                }
                lastSource = (block.id, overlap.upperBound)
            }
        }
        return result
    }

    func arrangedMarkers(_ slices: [SectionSlice]) -> [MIDIMarker] {
        var result = [MIDIMarker]()
        for slice in slices where !slice.source.isEmpty {
            let first = sectionIndex(markers) { $0.tick < slice.source.lowerBound }
            for marker in markers[first...] {
                guard marker.tick < slice.source.upperBound else { break }
                result.append(MIDIMarker(tick: marker.tick + slice.delta, name: marker.name))
            }
        }
        return result
    }
}

// Global lanes are ordered. Seek independently for each copied or moved slice.
private func sectionIndex<Event>(_ events: [Event], before: (Event) -> Bool) -> Int {
    var low = 0
    var high = events.count
    while low < high {
        let mid = (low + high) / 2
        if before(events[mid]) { low = mid + 1 } else { high = mid }
    }
    return low
}
