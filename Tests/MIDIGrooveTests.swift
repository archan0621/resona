import XCTest
@testable import Resona

final class MIDIGrooveTests: XCTestCase {
    func testPatternTransfersAcrossBarsAndPreservesMissingSlots() throws {
        let source = MIDIComposition(bars: 2, notes: [
            .init(pitch: 60, startTick: 270, velocity: 80),
            .init(pitch: 65, startTick: 250, velocity: 90),
            .init(pitch: 70, startTick: 240, velocity: 1, muted: true)])
        let groove = try XCTUnwrap(MIDIGroove(song: source, selection: .init(time: 0..<480), step: 240))
        XCTAssertEqual(MIDIGroove.read(try JSONEncoder().encode(groove)), groove)
        var target = MIDIComposition(bars: 2, notes: [
            .init(pitch: 44, startTick: 2160), .init(pitch: 55, startTick: 2400)])
        let scope = QuantizeSelection(notes: Set(target.notes.map(\.id)))
        XCTAssertEqual(target.correct(.groove(groove, 50, false), selection: scope), 1)
        XCTAssertEqual(target.notes[0].startTick, 2170)
        XCTAssertEqual(target.notes[0].velocity, 96)
        XCTAssertEqual(target.correct(.groove(groove, 100, true), selection: scope), 1)
        XCTAssertEqual(target.notes[0].startTick, 2180)
        XCTAssertEqual(target.notes[0].velocity, 85)
        XCTAssertEqual(target.correct(.groove(groove, 100, true), selection: scope), 0)
        target.correct(.time(nil), selection: scope)
        XCTAssertEqual(target.notes.map(\.startTick), [2160, 2400])
    }

    func testSelectionBoundsAndInvalidCapture() throws {
        let source = MIDIComposition(notes: [.init(pitch: 60, startTick: 153)])
        XCTAssertNil(MIDIGroove(song: source, selection: .init(time: 0..<100), step: 120))
        XCTAssertNil(MIDIGroove(song: source, selection: .init(), step: 0))
        let groove = try XCTUnwrap(MIDIGroove(song: source, selection: .init(), step: 120))
        var target = MIDIComposition(notes: [.init(pitch: 60, startTick: 120, durationTicks: 30)])
        target.correct(.groove(groove, 100, false), selection: .init(time: 120..<135))
        XCTAssertEqual(target.notes[0].startTick, 134)
    }
}
