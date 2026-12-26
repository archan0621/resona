import XCTest
@testable import Resona

final class GoToPositionTests: XCTestCase {
    func testPartialBeatAndMeterChange() throws {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 1033, meter: MIDIMeter(7, 8))])
        let song = MIDIComposition(bars: 3, meter: meter)
        var position = GoToPosition(song: song, tick: 1032)
        XCTAssertEqual([position.bar, position.beat, position.offset], ["1", "3", "72"])
        XCTAssertEqual(try position.resolve(.musical, in: song), 1032)
        position.offset = "73"
        XCTAssertThrowsError(try position.resolve(.musical, in: song))
        position.bar = "2"
        position.beat = "7"
        position.offset = "239"
        XCTAssertEqual(try position.resolve(.musical, in: song), 2712)
        position.offset = "240"
        XCTAssertThrowsError(try position.resolve(.musical, in: song))
        position.offset = "0"
        position.beat = "8"
        XCTAssertThrowsError(try position.resolve(.musical, in: song))
        position.beat = "1"
        for invalid in ["0", "4", "-1", "1.5", "", String(repeating: "9", count: 80)] {
            position.bar = invalid
            XCTAssertThrowsError(try position.resolve(.musical, in: song))
        }
    }

    func testTimeUsesTempoChangesAndExcludesProjectEnd() throws {
        var song = MIDIComposition(bpm: 120, bars: 4)
        song.tempoEvents = [.init(tick: 1920, bpm: 60)]
        var position = GoToPosition(song: song, tick: 2160)
        XCTAssertEqual(position.elapsed, "0:02.500")
        XCTAssertEqual(try position.resolve(.time, in: song), 2160)
        position.elapsed = "2,5"
        XCTAssertEqual(try position.resolve(.time, in: song), 2160)
        position.elapsed = "0:00:03"
        XCTAssertEqual(try position.resolve(.time, in: song), 2400)
        for invalid in ["14", "1:60", "-1", "2.1234567", "NaN", "1e2", "1:2:3:4", "2..3", "", "0::1"] {
            position.elapsed = invalid
            XCTAssertThrowsError(try position.resolve(.time, in: song), invalid)
        }
    }

    func testClockRoundTripAtFastAndSlowTempos() throws {
        XCTAssertEqual(GoToPosition.clock(3600.001), "1:00:00.001")
        for bpm in [4, 999] {
            let song = MIDIComposition(bpm: bpm, bars: 1024)
            for tick in [0, 1, 477, 123456, song.endTick - 1] {
                let position = GoToPosition(song: song, tick: tick)
                XCTAssertEqual(try position.resolve(.time, in: song), tick)
                XCTAssertEqual(try position.resolve(.musical, in: song), tick)
            }
        }
    }

    func testMarkerSelectionUsesTickAndRejectsRemovedMarker() throws {
        var song = MIDIComposition()
        XCTAssertThrowsError(try GoToPosition(song: song, tick: 0).resolve(.marker, in: song))
        song.markers = [.init(tick: 120, name: "Intro"), .init(tick: 1920, name: "Intro")]
        let position = GoToPosition(song: song, tick: 2048)
        XCTAssertEqual(try position.resolve(.marker, in: song), 1920)
        XCTAssertEqual(try GoToPosition(song: song, tick: 0).resolve(.marker, in: song), 120)
        song.markers.removeLast()
        XCTAssertThrowsError(try position.resolve(.marker, in: song))
    }
}
