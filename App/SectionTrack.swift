import Foundation

extension MIDITrack {
    func arranged(_ slices: [SectionSlice], meter: MIDIMeter) -> MIDITrack? {
        let sourceLimit = self.meter.tick(atBar: 1024)
        let destinationLimit = meter.tick(atBar: 1024)
        guard var cursor = slices.first?.start, cursor >= 0 else { return nil }
        for slice in slices {
            guard !slice.source.isEmpty, slice.source.lowerBound >= 0, slice.source.upperBound <= sourceLimit,
                  slice.start == cursor, slice.source.count <= destinationLimit - cursor else { return nil }
            cursor += slice.source.count
        }

        var result = self
        result.meter = meter
        result.accompaniment = nil
        result.session = nil
        guard !isPlaceholder else { return result }

        let blocks = regions
        let ordered = notes.sorted { $0.startTick < $1.startTick }
        let stationary = slices.filter { $0.delta == 0 }.map(\.source)
        var used = Set<UUID>()
        func identity(_ id: UUID, attack: Int, slice: SectionSlice) -> UUID {
            // When a copy precedes its original, reserve the original's identity for it.
            guard slice.source.contains(attack) || !slices.contains(where: { $0.source.contains(attack) }),
                  slice.delta == 0 || !stationary.contains(where: { $0.contains(attack) }),
                  used.insert(id).inserted else { return UUID() }
            return id
        }

        var layout = [MIDIRegion]()
        var events = [MIDINote]()
        for slice in slices {
            let range = slice.source
            for source in blocks where source.ticks.overlaps(range) {
                let span = source.ticks.clamped(to: range)
                var region = source
                region.id = identity(source.id, attack: source.startTick, slice: slice)
                region.startTick = span.lowerBound + slice.delta
                region.durationTicks = span.count
                // A cut into the source or its repeats has no complete original pass to link to.
                if span.lowerBound != source.startTick || span.upperBound <= source.sourceEnd {
                    region.loopPeriod = nil
                }
                layout.append(region)
            }

            func append(_ source: MIDINote, owner: MIDIRegion?) {
                let start = max(range.lowerBound, source.startTick)
                let end = min(range.upperBound, source.startTick + source.durationTicks)
                guard start < end else { return }
                var note = source
                note.id = identity(source.id, attack: source.startTick, slice: slice)
                note.startTick = start + slice.delta
                note.durationTicks = end - start
                // A held tail can become an attack outside its original muted region.
                if let owner, owner.isMuted, start >= owner.endTick { note.isMuted = true }
                if let tick = source.originalTick, range.contains(tick),
                   note.durationTicks == source.durationTicks, tick <= range.upperBound - note.durationTicks {
                    note.originalTick = tick + slice.delta
                } else {
                    note.originalTick = nil
                }
                events.append(note)
            }

            var index = 0
            for var note in ordered {
                if note.startTick >= range.upperBound { break }
                while index < blocks.count && blocks[index].endTick <= note.startTick { index += 1 }
                let owner = index < blocks.count && blocks[index].startTick <= note.startTick ? blocks[index] : nil
                if let loop = owner, loop.loopPeriod != nil, range.lowerBound > loop.startTick {
                    guard range.lowerBound < loop.endTick else { continue }
                    note.durationTicks = min(note.durationTicks, loop.sourceEnd - note.startTick)
                    for copy in loop.repeats(of: note, in: range) {
                        append(copy, owner: loop)
                    }
                }
                append(note, owner: owner)
            }
        }

        // Install the new source events without reconciling them against the old loops.
        result.regionLayout = nil
        result.regionBars = nil
        result.notes = events.sorted { $0.startTick < $1.startTick }
        result.regionLayout = layout
        result.controls = arrangedControls(slices)
        result.reconcileRegions()
        guard result.validControls(limit: cursor) else { return nil }
        return result
    }
}
