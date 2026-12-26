import XCTest
@testable import Resona

final class TransportShuttleTests: XCTestCase {
    func testDownbeatsAndPartialBarsInBothDirections() {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 2111, meter: MIDIMeter(3, 8))])
        let song = MIDIComposition(bars: 5, meter: meter)
        XCTAssertEqual(song.shuttleTick(from: 2000, forward: false), 1920)
        XCTAssertEqual(song.shuttleTick(from: 2000, forward: true), 2111)
        XCTAssertEqual(song.shuttleTick(from: 2111, forward: false), 1920)
        XCTAssertEqual(song.shuttleTick(from: 2111, forward: true), 2831)
        XCTAssertEqual(song.shuttleTick(from: 2831, forward: false), 2111)
    }

    func testBeatsCrossTruncatedAndChangingBeatUnits() {
        let meter = MIDIMeter(3, 8, changes: [.init(tick: 580, meter: MIDIMeter(2, 2))])
        let song = MIDIComposition(bars: 3, meter: meter)
        XCTAssertEqual(song.shuttleTick(from: 499, forward: false, byBeat: true), 480)
        XCTAssertEqual(song.shuttleTick(from: 480, forward: true, byBeat: true), 580)
        XCTAssertEqual(song.shuttleTick(from: 580, forward: false, byBeat: true), 480)
        XCTAssertEqual(song.shuttleTick(from: 580, forward: true, byBeat: true), 1540)
        XCTAssertEqual(song.shuttleTick(from: 1540, forward: false, byBeat: true), 580)
    }

    func testBothStepSizesClampAtSeekableProjectLimits() {
        let song = MIDIComposition(bars: 1)
        for byBeat in [false, true] {
            XCTAssertEqual(song.shuttleTick(from: 0, forward: false, byBeat: byBeat), 0)
            XCTAssertEqual(song.shuttleTick(from: song.endTick - 2, forward: true, byBeat: byBeat), song.endTick - 1)
            XCTAssertEqual(song.shuttleTick(from: song.endTick - 1, forward: true, byBeat: byBeat), song.endTick - 1)
            XCTAssertEqual(song.shuttleTick(from: .max, forward: true, byBeat: byBeat), song.endTick - 1)
            XCTAssertEqual(song.shuttleTick(from: .min, forward: false, byBeat: byBeat), 0)
        }
    }
}
