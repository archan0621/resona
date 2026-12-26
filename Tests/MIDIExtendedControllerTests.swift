import AVFoundation
import CoreMIDI
import XCTest
@testable import Resona

final class MIDIExtendedControllerTests: XCTestCase {
    func testSevenTenElevenAndPedalRoundTripAndChaseIntoSelection() throws {
        var song = MIDIComposition(bars: 1, notes: [.init(pitch: 64, startTick: 0, durationTicks: 720)])
        song.current.controls = [
            .init(tick: 0, kind: .volume, value: 0),
            .init(tick: 30, kind: .pan, value: 0),
            .init(tick: 60, kind: .expression, value: 0),
            .init(tick: 90, kind: .sustain, value: 84),
            .init(tick: 240, kind: .expression, value: 90),
            .init(tick: 480, kind: .sustain, value: 0)
        ]
        let bytes = song.midiData()
        let expected: [(UInt8, UInt8)] = [(7, 0), (10, 0), (11, 0), (64, 84)]
        for (cc, value) in expected {
            XCTAssertNotNil(bytes.range(of: Data([0xb0, cc, value])))
        }
        XCTAssertEqual(try MIDIComposition.readMIDI(bytes).current.controls, song.current.controls)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        let excerpt = try XCTUnwrap(song.excerpt(in: 120..<600))
        XCTAssertEqual(excerpt.current.controls.map(\.value), [0, 0, 0, 84, 90, 0])
        XCTAssertEqual(excerpt.current.controls.map(\.tick), [0, 0, 0, 0, 120, 360])
        let window = PlaybackWindow(end: 1920, start: 120, cycle: 120..<600, leadInBeats: 0)
        XCTAssertEqual(window.expression(song.current, at: 120)[.pan], 0)
        XCTAssertEqual(window.expression(song.current, at: 240)[.expression], 90)
        XCTAssertEqual(window.expression(song.current, at: 600)[.sustain], 84)
        XCTAssertEqual(window.expression(song.current, at: 599)[.sustain], 0)
    }

    func testLoopResetAndOverdubRestorePerLaneDefaults() {
        var track = MIDITrack()
        var region = MIDIRegion(startTick: 0, durationTicks: 960)
        region.loopPeriod = 480
        track.regionLayout = [region]
        track.controls = [.init(tick: 240, kind: .volume, value: 0),
                          .init(tick: 240, kind: .pan, value: 0),
                          .init(tick: 240, kind: .expression, value: 0)]
        XCTAssertEqual(track.playbackControls.filter { $0.tick == 480 }.map(\.value), [100, 64, 127])
        var take = MIDITake(endTick: 1920, recordPedal: true)
        var initial = MIDIExpression()
        initial[.volume] = 20
        initial[.pan] = 0
        initial[.expression] = 0
        take.seedExpression(initial, at: 8)
        take.receive(.press(60, 100), at: 8)
        take.receive(.pedal(true), at: 16)
        take.receive(.lift(60), at: 24)
        take.receive(.pedal(false), at: 170)
        var recorded = MIDITrack()
        recorded.overdub(take, until: 192)
        XCTAssertEqual(recorded.notes.first?.durationTicks, 16)
        XCTAssertEqual(recorded.controls.filter { $0.kind == .sustain }.map(\.value), [127, 0])
        XCTAssertEqual(recorded.controls.filter { $0.tick == 8 }.map(\.value), [20, 0, 0])
        XCTAssertEqual(recorded.controls.filter { $0.tick == 192 }.map(\.value), [100, 64, 127])
    }

    func testHardwareControlDecodingAndLaneCoverage() {
        var list = MIDIEventList()
        let words = [MIDI1UPControlChange(0, 2, 7, 65), MIDI1UPControlChange(0, 2, 10, 0),
                     MIDI1UPControlChange(0, 2, 11, 0), MIDI1UPControlChange(0, 2, 64, 64)]
        let packet = MIDIEventListInit(&list, ._1_0)
        XCTAssertNotNil(MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, words.count, words))
        XCTAssertEqual(MIDIInputMessage.decode(&list).map(\.action),
                       [.controller(.volume, 65), .controller(.pan, 0), .controller(.expression, 0), .pedal(true)])
        XCTAssertEqual(MIDILaneParameter.allCases.compactMap(\.controller), MIDIControlPoint.Kind.allCases)
    }

    func testSequencerResetsLateControlsOnBothChannelsAtCycleStart() {
        var track = MIDITrack()
        track.controls = [.init(tick: 240, kind: .volume, value: 0), .init(tick: 240, kind: .pan, value: 12),
                          .init(tick: 240, kind: .expression, value: 4), .init(tick: 240, kind: .sustain, value: 127)]
        let window = PlaybackWindow(end: 1920, start: 0, cycle: 0..<480, leadInBeats: 0)
        let engine = AVAudioEngine()
        let sequence = AVAudioSequencer(audioEngine: engine)
        let lane = sequence.createAndAppendTrack()
        window.write(track, to: lane)
        var channels = [UInt32: [Int: UInt32]]()
        lane.enumerateEvents(in: AVMakeBeatRange(0, 0.25)) { event, _, _ in
            if let cc = event as? AVMIDIControlChangeEvent {
                channels[cc.channel, default: [:]][cc.messageType.rawValue] = cc.value
            }
        }
        for channel: UInt32 in [0, 1] {
            XCTAssertEqual(channels[channel], [7: 100, 10: 64, 11: 127, 64: 0])
        }
    }
}

extension MIDIExtendedControllerTests {
    func testGridRampSnapsAcrossShortFinalDivisionInEitherDirection() {
        var track = MIDITrack()
        track.meter = MIDIMeter(3, 8)
        var reverse = MIDIControlStroke(track, kind: .expression, end: 1440, mode: .ramp,
                                        curve: .easeIn, grid: 480)
        reverse.draw(&track, tick: 1210, value: 90, tolerance: 0)
        reverse.draw(&track, tick: 465, value: 0, tolerance: 0)
        XCTAssertEqual(track.controls.map(\.tick), [480, 720, 1200])
        XCTAssertEqual(track.controls.map(\.value), [0, 10, 90])

        var forwardTrack = MIDITrack()
        forwardTrack.meter = track.meter
        var forward = MIDIControlStroke(forwardTrack, kind: .expression, end: 1440, mode: .ramp,
                                        curve: .easeIn, grid: 480)
        forward.draw(&forwardTrack, tick: 465, value: 0, tolerance: 0)
        forward.draw(&forwardTrack, tick: 1210, value: 90, tolerance: 0)
        XCTAssertEqual(forwardTrack.controls, track.controls)
    }

    func testSelectionCurvePreservesOtherLanesAndRestoresOverwrittenValue() {
        var track = MIDITrack()
        let pan = MIDIControlPoint(tick: 130, kind: .pan, value: 55)
        track.controls = [pan, .init(tick: 140, kind: .bend, value: -800)]
        let ramp = MIDIControlStroke(track, kind: .bend, end: 1920, mode: .ramp,
                                     curve: .smooth, grid: 120)
        let result = ramp.filling(60..<301, from: -8000, to: 8000)
        let bend = result.controls.filter { $0.kind == .bend }
        XCTAssertEqual(bend.map(\.tick), [60, 120, 240, 300, 301])
        XCTAssertEqual(bend.map(\.value), [-8000, -5500, 5500, 8000, -800])
        XCTAssertEqual(result.controls.filter { $0.kind == .pan }, [pan])
        XCTAssertEqual(ramp.filling(50..<50, from: 1, to: 2), track)
    }

    func testFillingSourceDoesNotChangeLaterLoopPasses() {
        var track = MIDITrack()
        var region = MIDIRegion(startTick: 0, durationTicks: 960)
        region.loopPeriod = 480
        track.regionLayout = [region]
        track.controls = [.init(tick: 120, kind: .volume, value: 40)]
        let later = track.expandedControls.filter { $0.tick >= 480 }
        let ramp = MIDIControlStroke(track, kind: .volume, end: 1920, mode: .ramp,
                                     curve: .easeOut, grid: 120)
        let result = ramp.filling(0..<241, from: 100, to: 0)
        XCTAssertEqual(result.controls.filter { $0.tick >= 480 }, later)
        XCTAssertEqual(result.controls.prefix(4).map(\.value), [100, 25, 0, 40])
    }
}
