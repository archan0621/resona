import XCTest
@testable import Resona

final class SessionCommitTests: XCTestCase {
    func testEachRoleUsesItsOwnInstrumentAndExactRegion() throws {
        var song = MIDIComposition(bars: 4, meter: MIDIMeter(3, 4))
        song.current.solo = true
        let original = song.current
        let ticks = 1510..<2450
        let note = MIDINote(pitch: 38, startTick: 1640, durationTicks: 810, velocity: 87)
        let voices: [(SessionRole, UInt8, Bool)] = [(.drums, 0, true), (.bass, 33, false), (.keys, 0, false)]
        for (role, program, drums) in voices {
            XCTAssertTrue(song.addPerformance([note], role: role, ticks: ticks))
            let added = song.current
            XCTAssertEqual(song.active, song.tracks.count - 1)
            XCTAssertEqual(added.regions.map(\.ticks), [ticks])
            XCTAssertEqual(added.meter, song.meter)
            XCTAssertTrue(added.solo)
            XCTAssertEqual(added.program, program)
            XCTAssertEqual(added.drums, drums)
            XCTAssertNil(added.customPatch)
            var committed = try XCTUnwrap(added.notes.first)
            XCTAssertNotEqual(committed.id, note.id)
            committed.id = note.id
            XCTAssertEqual(committed, note)
        }
        XCTAssertEqual(song.tracks.first, original)
        XCTAssertEqual(Set(song.tracks.flatMap(\.notes).map(\.id)).count, voices.count)
        XCTAssertEqual(Set(song.tracks.dropFirst().flatMap(\.regions).map(\.id)).count, voices.count)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testBadTakeDoesNotPartiallyAppend() {
        let original = MIDIComposition(bars: 1)
        var song = original
        let note = MIDINote(pitch: 60, startTick: 120, durationTicks: 120)
        for span in [-1..<240, 0..<0, 121..<240, 0..<239, 0..<1921] {
            XCTAssertFalse(song.addPerformance([note], role: .keys, ticks: span))
        }
        XCTAssertFalse(song.addPerformance([], role: .bass, ticks: 0..<240))
        for invalid in [
            MIDINote(pitch: -1, startTick: 0), MIDINote(pitch: 128, startTick: 0),
            MIDINote(pitch: 60, startTick: 0, durationTicks: 0),
            MIDINote(pitch: 60, startTick: 12, durationTicks: .max),
            MIDINote(pitch: 60, startTick: .max),
            MIDINote(pitch: 60, startTick: 0, velocity: 0)
        ] {
            XCTAssertFalse(song.addPerformance([note, invalid], role: .keys, ticks: 0..<1920))
        }
        XCTAssertEqual(song, original)
    }

    func testTrackLimitDoesNotChangeSelection() {
        var song = MIDIComposition()
        song.tracks = Array(repeating: MIDITrack(), count: 65_534)
        let note = MIDINote(pitch: 36, startTick: 0)
        XCTAssertFalse(song.addPerformance([note], role: .drums, ticks: 0..<480))
        XCTAssertEqual(song.tracks.count, 65_534)
        XCTAssertEqual(song.active, 0)
    }

    @MainActor
    func testSingleUndoRestoresTracksAndSelection() {
        let original = MIDIComposition(notes: [MIDINote(pitch: 72, startTick: 0)])
        let workspace = MIDIWorkspace(original)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        XCTAssertTrue(workspace.composition.addPerformance(original.notes, role: .keys, ticks: 0..<480))
        manager.endUndoGrouping()
        let edited = workspace.composition
        XCTAssertEqual(edited.active, 1)
        XCTAssertFalse(edited.current.solo)
        manager.undo()
        XCTAssertEqual(workspace.composition, original)
        XCTAssertFalse(manager.canUndo)
        manager.redo()
        XCTAssertEqual(workspace.composition, edited)
    }
}
