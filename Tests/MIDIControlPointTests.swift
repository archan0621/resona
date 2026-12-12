import XCTest
@testable import Resona

final class MIDIControlPointTests: XCTestCase {
    func testChannelStateAtExcerptBoundaryAndProjectRoundTrip() throws {
        var song = MIDIComposition(bars: 1, notes: [MIDINote(pitch: 60, startTick: 0, durationTicks: 1920)])
        song.current.controls = [
            .init(tick: 480, kind: .modulation, value: 66),
            .init(tick: 80, kind: .bend, value: -8192),
            .init(tick: 0, kind: .modulation, value: 80),
            .init(tick: 960, kind: .bend, value: 0),
            .init(tick: 480, kind: .modulation, value: 127),
            .init(tick: 1920, kind: .modulation, value: 0)
        ]
        XCTAssertEqual(song.current.controls.count, 5)
        let excerpt = try XCTUnwrap(song.excerpt(in: 480..<960))
        XCTAssertEqual(excerpt.current.controls, [.init(tick: 0, kind: .bend, value: -8192),
                                                  .init(tick: 0, kind: .modulation, value: 127)])
        let data = try MIDIProject(song).data()
        XCTAssertEqual(try MIDIProject.read(data).composition, song)
        let legacy = MIDIComposition()
        XCTAssertEqual(try MIDIProject.read(MIDIProject(legacy).data()).composition, legacy)
    }

    func testRejectMalformedControllers() {
        var song = MIDIComposition(bars: 1)
        for point in [MIDIControlPoint(tick: -1, kind: .bend, value: 0),
                      .init(tick: 1921, kind: .bend, value: 0),
                      .init(tick: 0, kind: .bend, value: 8192),
                      .init(tick: 0, kind: .modulation, value: 128)] {
            song.current.controls = [point]
            XCTAssertThrowsError(try MIDIProject(song).data())
        }
        song.current.controlEvents = [.init(tick: 1, kind: .bend, value: 50), .init(tick: 0, kind: .bend, value: 0)]
        XCTAssertThrowsError(try MIDIProject(song).data())
    }
}

extension MIDIControlPointTests {
    func testRecordingCapturesHeldWheelAndRestoresAutomationAfterPunchOut() throws {
        var song = MIDIComposition(bars: 1)
        song.current.controls = [.init(tick: 150, kind: .modulation, value: 55),
                                 .init(tick: 250, kind: .bend, value: 4000)]
        var take = MIDITake(bars: 1)
        take.seedExpression(MIDIExpression(bend: -8192), at: 60)
        take.receive(.press(60, 92), at: 60)
        take.receive(.control(.modulation, 100), at: 200)
        take.receive(.control(.bend, 500), at: 250)
        take.receive(.control(.bend, 0), at: 250)
        song.current.overdub(take, until: 360)
        XCTAssertEqual(song.notes.first?.durationTicks, 300)
        XCTAssertEqual(song.current.controls, [.init(tick: 60, kind: .bend, value: -8192),
                                              .init(tick: 150, kind: .modulation, value: 55),
                                              .init(tick: 200, kind: .modulation, value: 100),
                                              .init(tick: 250, kind: .bend, value: 0),
                                              .init(tick: 360, kind: .bend, value: 4000),
                                              .init(tick: 360, kind: .modulation, value: 55)])
        var wheels = MIDITake(bars: 1)
        wheels.receive(.control(.bend, -400), at: 400)
        song.current.overdub(wheels, until: 500)
        XCTAssertEqual(song.notes.count, 1)
        XCTAssertEqual(song.current.controls.last, .init(tick: 500, kind: .bend, value: 4000))
        XCTAssertEqual(try MIDIComposition.readMIDI(song.midiData()).current.controls, song.current.controls)
    }
}
