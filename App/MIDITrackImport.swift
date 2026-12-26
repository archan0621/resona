import Foundation

extension MIDIComposition {
    /// Insert decoded MIDI in musical time. Both projects already use the same PPQ.
    /// Leave activation to the editor so it can clear the previous selection first.
    @discardableResult
    mutating func insertMIDITracks(_ source: MIDIComposition, at tick: Int) throws -> Set<RegionKey> {
        let parts = source.tracks.filter { !$0.notes.isEmpty || !$0.controls.isEmpty }
        guard !parts.isEmpty else { throw ImportError.empty }
        guard tracks.count + parts.count < 65535 else { throw ImportError.tooManyTracks }

        let limit = meter.tick(atBar: 1024)
        guard (0..<limit).contains(tick), (1...1024).contains(source.bars),
              source.endTick <= limit - tick else { throw ImportError.tooLong }

        var inserted = Set<RegionKey>()
        var additions = [MIDITrack]()
        for part in parts {
            let copy = try part.importCopy(at: tick, sourceEnd: source.endTick, meter: meter)
            additions.append(copy)
            for block in copy.regions {
                inserted.insert(RegionKey(track: copy.id, region: block.id))
            }
        }

        var result = self
        result.tracks += additions
        result.bars = max(bars, meter.bars(covering: tick + source.endTick))
        guard result.hasSafeLoopExpansion else { throw MIDIProject.Failure.invalid }
        self = result
        return inserted
    }
}

private extension MIDITrack {
    func importCopy(at tick: Int, sourceEnd: Int, meter: MIDIMeter) throws -> MIDITrack {
        guard validControls(limit: sourceEnd) else { throw MIDIProject.Failure.invalid }
        var copy = self
        copy.id = UUID()
        // Clear the old layout before moving notes. Otherwise reconciliation can
        // create regions in the gaps or detach a loop at its original position.
        copy.regionLayout = nil
        copy.regionBars = nil
        copy.accompaniment = nil
        copy.meter = meter
        copy.notes = try notes.map { note in
            guard (0..<sourceEnd).contains(note.startTick), note.durationTicks > 0,
                  note.durationTicks <= sourceEnd - note.startTick else { throw MIDIComposition.ImportError.tooLong }
            var moved = note
            moved.id = UUID()
            moved.startTick += tick
            if let original = note.originalTick, (0..<sourceEnd).contains(original) {
                moved.originalTick = original + tick
            }
            return moved
        }
        copy.controlEvents = controlEvents?.map {
            MIDIControlPoint(tick: $0.tick + tick, kind: $0.kind, value: $0.value)
        }
        // Materialize implicit regions on the source grid before changing meter.
        copy.regionLayout = try regions.map { region in
            guard (0..<sourceEnd).contains(region.startTick), region.durationTicks > 0,
                  region.durationTicks <= sourceEnd - region.startTick else { throw MIDIComposition.ImportError.tooLong }
            var moved = region
            moved.id = UUID()
            moved.startTick += tick
            return moved
        }
        return copy
    }
}
