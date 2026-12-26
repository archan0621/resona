import XCTest
@testable import Resona

final class MIDIActivityDisplayTests: XCTestCase {
    func testInputChannelsAreOneBasedAndInstrumentHasNoInventedChannel() {
        let note = MIDIInputMessage.Action.note(60, 107)
        XCTAssertEqual(MIDIActivitySignal(action: note, channel: 15).text, "16 " + MIDINote.name(60) + " 107")
        XCTAssertEqual(MIDIActivitySignal(action: .note(60, 0)).text, MIDINote.name(60) + " off")
        XCTAssertEqual(MIDIActivitySignal(action: .controller(.pan, 43), channel: 0).text, "1 CC10 43")
        XCTAssertEqual(MIDIActivitySignal(action: .pitchBend(-8192)).text, "PB -8192")
    }

    func testTrackEventsCrossedOnceAndNoStaleSignalAfterRewind() {
        var track = MIDITrack(notes: [MIDINote(pitch: 60, startTick: 0),
                                      MIDINote(pitch: 62, startTick: 120, muted: true),
                                      MIDINote(pitch: 64, startTick: 240, velocity: 111)])
        track.controls = [.init(tick: 80, kind: .bend, value: -9), .init(tick: 200, kind: .volume, value: 55)]
        let index = MIDIActivityTimeline(track)
        XCTAssertEqual(index.latest(after: -1, through: 0), .note(60, 96))
        XCTAssertEqual(index.latest(after: 0, through: 130), .pitchBend(-9))
        XCTAssertNil(index.latest(after: 80, through: 199))
        XCTAssertEqual(index.latest(after: 100, through: 210), .controller(.volume, 55))
        XCTAssertEqual(index.latest(after: 200, through: 245), .note(64, 111))
        XCTAssertNil(index.latest(after: 245, through: 150))
        XCTAssertEqual(index.latest(after: 245, through: 0), .note(60, 96))
        track.muted = true
        XCTAssertNil(MIDIActivityTimeline(track).latest(after: -1, through: 480))
    }
}
