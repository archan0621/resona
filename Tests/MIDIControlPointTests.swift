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
