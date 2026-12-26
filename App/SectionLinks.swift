import Foundation

extension MIDITrack {
    /// Reattach a generator only when it can reproduce the actual projected take.
    /// Keep projected identities and controller events, including boundary chases.
    mutating func restoreSectionLinks(from original: MIDITrack, slices: [SectionSlice], chords: [ChordBlock]) {
        guard original.session != nil || original.accompaniment != nil,
              let last = slices.last, let layout = regionLayout,
              layout.allSatisfy({ $0.loopPeriod == nil && $0.isMuted == layout.first?.isMuted }) else { return }
        let end = last.start + last.source.count
        guard ChordBlock.valid(chords, limit: end) else { return }

        var proposed = self
        let rendered: [MIDINote]
        if let recipe = original.session {
            guard original.accompaniment == nil, recipe.valid,
                  original.regionLayout?.count == 1, original.regionLayout?.first?.loopPeriod == nil,
                  var region = layout.first else { return }
            // One recipe owns one continuous span. Never extend it into a gap
            // belonging to unrelated sections, even when the gap is silent.
            for part in layout.dropFirst() {
                guard region.endTick == part.startTick else { return }
                region.durationTicks += part.durationTicks
            }
            rendered = SessionArrangement(ticks: region.ticks, meter: meter, chords: chords, settings: recipe).generate()
            proposed.regionLayout = [region]
            proposed.session = recipe
        } else if let source = original.playingMap {
            let map = source.projected(over: slices)
            guard !drums, map.valid(limit: end), map.base.pattern == original.accompaniment else { return }
            proposed.perform(map, over: chords)
            rendered = proposed.notes
        } else {
            return
        }

        // Regeneration creates fresh UUIDs. All other note data must survive,
        // including muted attacks and the exact ordering of simultaneous notes.
        guard notes.elementsEqual(rendered, by: { existing, simulated in
            var note = simulated
            note.id = existing.id
            return note == existing
        }), proposed.playbackControls == playbackControls else { return }
        regionLayout = proposed.regionLayout
        accompaniment = proposed.accompaniment
        performance = proposed.performance
        session = proposed.session
    }
}

private extension PerformanceMap {
    func projected(over slices: [SectionSlice]) -> PerformanceMap {
        var result = PerformanceMap(base: base)
        guard !sections.isEmpty else { return result }
        var previous: (index: Int, end: Int)?
        for slice in slices {
            var low = 0
            var high = sections.count
            while low < high {
                let mid = (low + high) / 2
                if sections[mid].ticks.upperBound <= slice.source.lowerBound { low = mid + 1 }
                else { high = mid }
            }
            for i in low..<sections.count {
                let section = sections[i]
                guard section.ticks.lowerBound < slice.source.upperBound else { break }
                let span = section.ticks.clamped(to: slice.source)
                let start = span.lowerBound + slice.delta
                let end = span.upperBound + slice.delta
                // A section boundary can restart an arpeggio. Merge only if the
                // original continuous section was split by the projection itself.
                if previous?.index == i, previous?.end == span.lowerBound, let last = result.sections.last,
                   last.ticks.upperBound == start {
                    result.sections[result.sections.count - 1].ticks = last.ticks.lowerBound..<end
                } else {
                    result.sections.append(Section(ticks: start..<end, style: section.style))
                }
                previous = (i, span.upperBound)
            }
        }
        return result
    }
}
