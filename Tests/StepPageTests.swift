import XCTest
@testable import Resona

final class StepPageTests: XCTestCase {
    func testPartialPageAndOffGridEvents() {
        let page = StepPage(tick: 2201, division: 120, endTick: 2201)
        XCTAssertEqual(page.start, 1920)
        XCTAssertEqual(page.count, 3)
        let cells = page.cells([MIDINote(pitch: 60, startTick: 1921),
                                MIDINote(pitch: 60, startTick: 2160, velocity: 55),
                                MIDINote(pitch: 60, startTick: 2160, velocity: 88)])
        XCTAssertEqual(cells[60], [nil, nil, 88])
    }
}
