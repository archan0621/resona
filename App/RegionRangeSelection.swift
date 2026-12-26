enum RegionRangeSelection {
    /// Convert region-local pointer positions into an absolute project selection.
    static func ticks(from start: Double, to end: Double, region: MIDIRegion,
                      view: ArrangementViewport, snap: ArrangementSnap, division: Int) -> Range<Int> {
        guard region.durationTicks > 0 else { return region.startTick..<region.startTick }
        let left = view.xForTick(region.startTick)
        let last = view.tickWidth(region.durationTicks - 1)
        // The right edge belongs to the next region. Anchor both pointers
        // inside this one before snapping, then clip partial cells at either end.
        func position(_ x: Double) -> Double { left + min(last, max(0, x)) }
        return view.selection(from: position(start), to: position(end), snap: snap, division: division)
            .clamped(to: region.ticks)
    }
}
