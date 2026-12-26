import XCTest
@testable import Resona

final class LargeTimeDisplayTests: XCTestCase {
    @MainActor
    func testStoppedSeekAndRetimeKeepBothDisplaysAligned() throws {
        let transport = MIDITransport()
        let original = MIDIComposition(bpm: 120, bars: 8)
        transport.seek(to: 2400, in: original)
        let initial = LargeTimeReading(song: original, transport: transport)
        XCTAssertEqual(initial.beats, "0002  02  000")
        XCTAssertEqual(initial.time, "00:00:02.500")
        XCTAssertEqual(initial.status, "STOP")

        var edited = original
        edited.tempoEvents = [.init(tick: 1920, bpm: 60)]
        XCTAssertTrue(edited.setSignature(MIDIMeter(7, 8), at: 1920))
        try transport.synchronize(from: original, to: edited)
        let changed = LargeTimeReading(song: edited, transport: transport)
        XCTAssertEqual(changed.beats, "0002  03  000")
        XCTAssertEqual(changed.time, "00:00:03.000")
        XCTAssertEqual(changed.signature, "7/8")
        XCTAssertEqual(changed.bpm, 60)
        transport.seek(to: 960, in: edited)
        let earlier = LargeTimeReading(song: edited, transport: transport)
        XCTAssertEqual(earlier.beats, "0001  03  000")
        XCTAssertEqual(earlier.time, "00:00:01.000")
        XCTAssertEqual(earlier.signature, "4/4")
        XCTAssertEqual(earlier.bpm, 120)
    }

    func testPartialBarAndCountIn() {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 1033, meter: MIDIMeter(3, 8))])
        let song = MIDIComposition(bars: 3, meter: meter)
        let before = LargeTimeReading(song: song, tick: 1032, playing: true, countIn: 1)
        XCTAssertEqual(before.beats, "0001  03  072")
        XCTAssertEqual(before.status, "COUNT IN  1")
        let after = LargeTimeReading(song: song, tick: 1033, playing: true)
        XCTAssertEqual(after.beats, "0002  01  000")
        XCTAssertEqual(after.status, "PLAY")
        XCTAssertEqual(after.signature, "3/8")
    }

    func testClockRolloversAndBoundaryPositions() {
        XCTAssertEqual(LargeTimeReading.clock(59.9999), "00:01:00.000")
        XCTAssertEqual(LargeTimeReading.clock(3599.9999), "01:00:00.000")
        XCTAssertEqual(LargeTimeReading.clock(360000.128), "100:00:00.128")
        let song = MIDIComposition(bpm: 120, bars: 2)
        let end = LargeTimeReading(song: song, tick: song.endTick)
        XCTAssertEqual(end.time, "00:00:04.000")
        XCTAssertEqual(end.beats, "0002  04  479")
        XCTAssertEqual(LargeTimeReading(song: song, tick: -1).time, "00:00:00.000")
    }
}
