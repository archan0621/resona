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

extension MIDIControlPointTests {
    func testControlPencilInterpolatesBothWaysClampsAndProtectsOtherLanes() {
        let note = MIDINote(pitch: 60, startTick: 0)
        var track = MIDITrack(notes: [note])
        let other = MIDIControlPoint(tick: 8, kind: .modulation, value: 99)
        track.controls = [other, .init(tick: 33, kind: .bend, value: 0)]
        var pencil = MIDIControlStroke(track, kind: .bend, end: 33, mode: .pencil)
        pencil.draw(&track, tick: -50, value: -20000, tolerance: 7)
        pencil.draw(&track, tick: 16, value: 0, tolerance: 7)
        pencil.draw(&track, tick: 60, value: 9000, tolerance: 7)
        XCTAssertEqual(track.controls.filter { $0.kind == .bend }.map(\.tick), [0, 8, 16, 24, 32, 33])
        XCTAssertEqual(track.controls.filter { $0.kind == .bend }.map(\.value), [-8192, -4096, 0, 4096, 8191, 0])
        pencil.draw(&track, tick: 16, value: 1, tolerance: 1)
        XCTAssertEqual(track.controls.filter { $0.kind == .bend }.map(\.value), [-8192, -4096, 1, 4096, 8191, 0])
        XCTAssertEqual(track.controls.filter { $0.kind == .modulation }, [other])
        XCTAssertEqual(track.notes, [note])
    }

    func testControlRampRestoresPriorPreviewAndPreservesOtherEdits() {
        var track = MIDITrack()
        let original = MIDIControlPoint(tick: 24, kind: .modulation, value: 90)
        track.controls = [original]
        var ramp = MIDIControlStroke(track, kind: .modulation, end: 100, mode: .ramp)
        ramp.draw(&track, tick: 16, value: -3, tolerance: 0)
        ramp.draw(&track, tick: 32, value: 180, tolerance: 0)
        XCTAssertEqual(track.controls.map(\.value), [0, 64, 127])
        let incoming = MIDINote(pitch: 60, startTick: 2)
        track.notes.append(incoming)
        let bend = MIDIControlPoint(tick: 23, kind: .bend, value: 200)
        track.controls.append(bend)
        ramp.draw(&track, tick: 0, value: 120, tolerance: 0)
        XCTAssertEqual(track.controls.map(\.tick), [0, 8, 16, 23, 24])
        XCTAssertEqual(track.controls.map(\.value), [120, 60, 0, 200, 90])
        XCTAssertEqual(track.notes, [incoming])
        ramp.draw(&track, tick: 16, value: 100, tolerance: 0)
        XCTAssertEqual(track.controls, [.init(tick: 16, kind: .modulation, value: 100), bend, original])
    }

    func testControlEraseToleranceAndRepeatIsolation() throws {
        var song = MIDIComposition(bars: 3, notes: [MIDINote(pitch: 60, startTick: 0)])
        song.current.controls = [.init(tick: 120, kind: .bend, value: 800),
                                 .init(tick: 140, kind: .modulation, value: 70),
                                 .init(tick: 180, kind: .bend, value: 0)]
        song.current.setLoop(song.current.id, until: 5760, limit: 3)
        let initial = song.current
        var erase = MIDIControlStroke(initial, kind: .bend, end: 5760, mode: .erase)
        erase.draw(&song.current, tick: 2080, value: 0, tolerance: 2)
        XCTAssertEqual(song.current, initial)
        erase.draw(&song.current, tick: 2043, value: 0, tolerance: 3)
        erase.draw(&song.current, tick: 2097, value: 0, tolerance: 3)
        XCTAssertTrue(song.current.loopedRegions.isEmpty)
        XCTAssertEqual(song.current.notes.map(\.startTick), [0, 1920, 3840])
        XCTAssertEqual(song.current.controls.filter { $0.kind == .bend }.map(\.tick), [120, 180, 3960, 4020])
        XCTAssertEqual(song.current.controls.filter { $0.kind == .modulation },
                       initial.playbackControls.filter { $0.kind == .modulation })
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testControlRampRetractionRelinksRepeatsAndPencilPreservesLaterPasses() {
        var track = MIDITrack(notes: [MIDINote(pitch: 60, startTick: 0)])
        track.controls = [.init(tick: 12, kind: .bend, value: 512), .init(tick: 64, kind: .bend, value: 0)]
        track.setLoop(track.id, until: 5760, limit: 3)
        let initial = track
        var ramp = MIDIControlStroke(track, kind: .bend, end: 5760, mode: .ramp)
        ramp.draw(&track, tick: 1800, value: -80, tolerance: 0)
        ramp.draw(&track, tick: 2100, value: 80, tolerance: 0)
        XCTAssertTrue(track.loopedRegions.isEmpty)
        ramp.draw(&track, tick: 1880, value: 40, tolerance: 0)
        XCTAssertEqual(track.regions, initial.regions)
        XCTAssertEqual(track.notes, initial.notes)
        XCTAssertFalse(track.controls.contains { $0.tick >= 1920 })
        var pencil = MIDIControlStroke(track, kind: .bend, end: 5760, mode: .pencil)
        let last = track.playbackControls.filter { $0.tick >= 3840 }
        pencil.draw(&track, tick: 1870, value: 77, tolerance: 0)
        pencil.draw(&track, tick: 1960, value: 70, tolerance: 0)
        XCTAssertEqual(track.controls.filter { $0.tick >= 3840 }, last)
    }
}
