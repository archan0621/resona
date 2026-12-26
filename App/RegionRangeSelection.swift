enum RegionRangeSelection {
    // At overview zoom a whole-bar snap leaves no editable interior in a one-bar region.
    static func interiorSnap(_ mode: ArrangementSnap, region: MIDIRegion,
                             view: ArrangementViewport, division: Int) -> ArrangementSnap {
        guard mode == .smart else { return mode }
        let beat = view.meter.at(region.startTick).beatTicks
        let step = view.step(at: region.startTick, snap: mode, division: division)
        if step >= region.durationTicks && region.durationTicks <= beat {
            return division > 0 && division < region.durationTicks ? .division : .tick
        }
        return step > beat ? .beat : .smart
    }

    /// Convert region-local pointer positions into an absolute project selection.
    static func ticks(from start: Double, to end: Double, region: MIDIRegion,
                      view: ArrangementViewport, snap: ArrangementSnap, division: Int) -> Range<Int> {
        guard region.durationTicks > 0 else { return region.startTick..<region.startTick }
        let left = view.xForTick(region.startTick)
        let last = view.tickWidth(region.durationTicks - 1)
        // The right edge belongs to the next region. Anchor both pointers
        // inside this one before snapping, then clip partial cells at either end.
        func position(_ x: Double) -> Double { left + min(last, max(0, x)) }
        let mode = interiorSnap(snap, region: region, view: view, division: division)
        return view.selection(from: position(start), to: position(end), snap: mode, division: division)
            .clamped(to: region.ticks)
    }
}
