import XCTest
@testable import Resona

final class MIDIExpressionTests: XCTestCase {
    func testLastBendWinsUntilReleaseAndRepeatedKeysDoNotStealPriority() {
        var input = MIDIExpression()
        XCTAssertEqual(input.pitchBendValue, 8192)
        XCTAssertFalse(input.handle(keyCode: 0, down: true))
        XCTAssertTrue(input.handle(keyCode: 18, down: true))
        XCTAssertEqual(input.bend, -8192)
        XCTAssertEqual(input.pitchBendValue, 0)
        XCTAssertTrue(input.handle(keyCode: 19, down: true))
        input.handle(keyCode: 18, down: true)
        XCTAssertEqual(input.bend, 8191)
        XCTAssertEqual(input.pitchBendValue, 16383)
        input.handle(keyCode: 19, down: false)
        XCTAssertEqual(input.bend, -8192)
        input.handle(keyCode: 18, down: false)
        XCTAssertEqual(input, MIDIExpression())
    }

    func testPhysicalModulationKeysLatchIndependentlyOfPitch() {
        var input = MIDIExpression()
        input.handle(keyCode: 19, down: true)
        let codes: [UInt16] = [21, 23, 22, 26, 28, 20]
        for (keyCode, expected) in zip(codes, [25, 51, 76, 102, 127, 0]) {
            XCTAssertTrue(input.handle(keyCode: keyCode, down: true))
            XCTAssertTrue(input.handle(keyCode: keyCode, down: false))
            XCTAssertEqual(input.modulation, expected)
            XCTAssertEqual(input.bend, 8191)
        }
        XCTAssertFalse(input.handle(keyCode: 25, down: true))
        input.handle(keyCode: 19, down: false)
        XCTAssertEqual(input, MIDIExpression())
    }

    func testWheelAndPointerClampAndRestoreExternalBend() {
        var input = MIDIExpression(bend: 9000, modulation: -24)
        XCTAssertEqual(input.pitchBendValue, 16383)
        XCTAssertEqual(input.modulation, 0)
        input.modulation = 132
        input.bend = -10500
        XCTAssertEqual(input.pitchBendValue, 0)
        XCTAssertEqual(input.modulation, 127)
        input.bend = 480
        input.handle(keyCode: 19, down: true)
        input.dragBend(-0.5)
        XCTAssertEqual(input.pitchBendValue, 4096)
        input.dragBend(-2)
        XCTAssertEqual(input.pitchBendValue, 0)
        input.dragBend(nil)
        XCTAssertEqual(input.pitchBendValue, 16383)
        input.handle(keyCode: 19, down: false)
        XCTAssertEqual(input.bend, 480)
    }

    @MainActor
    func testLiveSamplerRetainsPendingControlsAndResetsOnSilenceAndTrackChange() throws {
        let piano = MIDILivePiano()
        defer { piano.close() }
        let expression = MIDIExpression(bend: 4096, modulation: 102)
        piano.setExpression(expression)
        let pianoTrack = MIDITrack()
        try piano.prepare(pianoTrack, mix: InstrumentMix(pianoTrack))
        XCTAssertEqual(piano.expression, expression)
        piano.silence()
        XCTAssertEqual(piano.expression, MIDIExpression())
        piano.setExpression(expression)
        let guitar = MIDITrack(program: 24)
        try piano.prepare(guitar, mix: InstrumentMix(guitar))
        XCTAssertEqual(piano.expression, MIDIExpression())
    }
}
