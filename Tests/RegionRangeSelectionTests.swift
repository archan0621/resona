import XCTest
@testable import Resona

final class RegionRangeSelectionTests: XCTestCase {
    func testSmartSelectionKeepsAnInteriorAtOverviewZoomAndHonorsExplicitBarMode() {
        let view = ArrangementViewport(bars: 16, width: 1020)
        let bar = MIDIRegion(startTick: 0, durationTicks: 1920)
        let beat = MIDIRegion(startTick: 0, durationTicks: 480)
        func select(_ region: MIDIRegion, _ snap: ArrangementSnap, _ x: Double, _ end: Double) -> Range<Int> {
            RegionRangeSelection.ticks(from: x, to: end, region: region, view: view, snap: snap, division: 120)
        }
        XCTAssertEqual(select(bar, .smart, 18, 44), 480..<1440)
        XCTAssertEqual(select(bar, .bar, 18, 44), 0..<1920)
        XCTAssertEqual(select(beat, .smart, 5, 6), 120..<240)
    }

    func testOffGridClicksSelectOnlyThePartOfTheCellInsideTheRegion() {
        let view = ArrangementViewport(bars: 1, width: 1920)
        let region = MIDIRegion(startTick: 77, durationTicks: 304)
        func click(_ x: Double) -> Range<Int> {
            RegionRangeSelection.ticks(from: x, to: x, region: region, view: view, snap: .division, division: 120)
        }
        XCTAssertEqual(click(-50), 77..<120)
        XCTAssertEqual(click(0), 77..<120)
        XCTAssertEqual(click(43), 120..<240)
        XCTAssertEqual(click(304), 360..<381)
        XCTAssertEqual(click(400), 360..<381)
    }

    func testLocalDragIsSymmetricAndTracksScrollAndZoom() {
        let region = MIDIRegion(startTick: 3847, durationTicks: 1040)
        for zoom in [0.0, 0.45, 1.0] {
            let view = ArrangementViewport(bars: 16, width: 817, zoom: zoom, start: 2.05)
            let first = view.tickWidth(243)
            let last = view.tickWidth(505)
            func drag(_ a: Double, _ b: Double) -> Range<Int> {
                RegionRangeSelection.ticks(from: a, to: b, region: region, view: view,
                                           snap: .division, division: 120)
            }
            XCTAssertEqual(drag(first, last), 4080..<4440)
            XCTAssertEqual(drag(last, first), drag(first, last))
            XCTAssertEqual(drag(-12, view.tickWidth(1500)), region.ticks)
        }
    }

    func testBeatCellsRespectPartialBarsAndChangingBeatLength() {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 1033, meter: MIDIMeter(7, 8))])
        let view = ArrangementViewport(bars: 3, width: 601, zoom: 0.4, meter: meter)
        let region = MIDIRegion(startTick: 900, durationTicks: 500)
        func drag(_ a: Int, _ b: Int) -> Range<Int> {
            RegionRangeSelection.ticks(from: view.tickWidth(a), to: view.tickWidth(b), region: region,
                                       view: view, snap: .beat, division: 120)
        }
        XCTAssertEqual(drag(63, 132), 960..<1033)
        XCTAssertEqual(drag(133, 133), 1033..<1273)
        XCTAssertEqual(drag(135, 63), 960..<1273)
        XCTAssertEqual(drag(500, 500), 1273..<1400)
    }

    func testRightEdgeAndSingleTickRegionsNeverSelectTheNextCell() {
        let view = ArrangementViewport(bars: 4, width: 513, zoom: 0.83, start: 1)
        for snap in ArrangementSnap.allCases {
            let tiny = MIDIRegion(startTick: 1919, durationTicks: 1)
            let single = RegionRangeSelection.ticks(from: 0, to: 10, region: tiny, view: view,
                                                   snap: snap, division: 120)
            XCTAssertEqual(single, tiny.ticks)
            let aligned = MIDIRegion(startTick: 960, durationTicks: 960)
            let right = view.tickWidth(aligned.durationTicks)
            let edge = RegionRangeSelection.ticks(from: right, to: right, region: aligned, view: view,
                                                 snap: snap, division: 120)
            XCTAssertTrue(edge.contains(1919))
            XCTAssertEqual(edge.upperBound, 1920)
            XCTAssertGreaterThanOrEqual(edge.lowerBound, aligned.startTick)
            if snap == .tick { XCTAssertEqual(edge, 1919..<1920) }
        }
    }
}
