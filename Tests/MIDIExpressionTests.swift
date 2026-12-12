import CoreMIDI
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

extension MIDIExpressionTests {
    func testCoreMIDIExpressionPacketsDecodeSignedBendAndControlChanges() {
        var list = MIDIEventList()
        let words = [
            MIDI1UPPitchBend(1, 7, 0, 0),
            MIDI1UPPitchBend(1, 7, 0, 64),
            MIDI1UPPitchBend(1, 7, 37, 65),
            MIDI1UPPitchBend(1, 7, 127, 127),
            MIDI1UPControlChange(1, 7, 1, 98),
            MIDI1UPControlChange(1, 7, 64, 127),
            MIDI1UPControlChange(1, 7, 121, 0),
            MIDI1UPControlChange(1, 7, 1, 0),
            MIDI1UPControlChange(1, 7, 123, 0)
        ]
        let packet = MIDIEventListInit(&list, ._1_0)
        XCTAssertNotNil(MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, words.count, words))
        let messages = MIDIInputMessage.decode(&list)
        XCTAssertTrue(messages.allSatisfy { $0.group == 1 && $0.channel == 7 })
        XCTAssertEqual(messages.map(\.action), [
            .pitchBend(-8192), .pitchBend(0), .pitchBend(165), .pitchBend(8191),
            .modulation(98), .pedal(true), .resetControllers, .modulation(0), .reset
        ])
    }

    func testControllerResetReleasesOnlyItsPedalWithoutLiftingHeldNotes() {
        var held = MIDIHeldKeys()
        let a = MIDIHeldKeys.Origin(source: 1, channel: 1)
        let b = MIDIHeldKeys.Origin(source: 1, channel: 2)
        XCTAssertEqual(held.route(.note(64, 99), from: a), [.press(64, 99)])
        XCTAssertEqual(held.route(.pedal(true), from: a), [.pedal(true)])
        XCTAssertEqual(held.route(.pedal(true), from: b), [])
        XCTAssertEqual(held.route(.pitchBend(-3940), from: a), [])
        XCTAssertEqual(held.route(.modulation(89), from: b), [])
        XCTAssertEqual(held.route(.resetControllers, from: a), [])
        XCTAssertEqual(held.route(.resetControllers, from: b), [.pedal(false)])
        XCTAssertEqual(held.route(.note(64, 0), from: a), [.lift(64)])
    }
}
