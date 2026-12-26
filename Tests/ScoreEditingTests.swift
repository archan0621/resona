import XCTest
@testable import Resona

final class ScoreEditingTests: XCTestCase {
    func testInsertAtGapAndExplicitEnds() throws {
        var song = MIDIComposition(bars: 1)
        let block = MIDIRegion(startTick: 500, durationTicks: 200)
        song.current.regionLayout = [block]
        for (tick, duration) in [(499, 1), (600, 100), (1910, 10)] {
            let id = try XCTUnwrap(ScoreEditing.insert(into: &song, tick: tick, pitch: 127,
                                                       duration: .max, velocity: 1))
            let note = try XCTUnwrap(song.notes.first { $0.id == id })
            XCTAssertEqual(note.durationTicks, duration)
            XCTAssertEqual(note.velocity, 1)
        }
        XCTAssertTrue(song.current.regions.contains(block))
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testMoveClampsWholeGroupAndOnlyChangesActiveTrack() {
        let a = MIDINote(pitch: 10, startTick: 100, durationTicks: 40, velocity: 72, muted: true)
        let b = MIDINote(pitch: 126, startTick: 700, durationTicks: 90)
        var song = MIDIComposition(notes: [a, b])
        let untouched = song.current
        song.tracks.append(MIDITrack(notes: [b, a], regionLayout: [
            MIDIRegion(startTick: 70, durationTicks: 300), MIDIRegion(startTick: 400, durationTicks: 400)
        ]))
        song.active = 1
        XCTAssertTrue(ScoreEditing.move(in: &song, ids: [a.id, b.id], ticks: .max, semitones: .max))
        XCTAssertEqual(song.notes.map(\.startTick), [710, 110])
        XCTAssertEqual(song.notes.map(\.pitch), [127, 11])
        XCTAssertEqual(song.notes.last?.velocity, 72)
        XCTAssertEqual(song.notes.last?.isMuted, true)
        XCTAssertTrue(ScoreEditing.move(in: &song, ids: [a.id, b.id], ticks: .min, semitones: .min))
        XCTAssertEqual(song.notes.map(\.startTick), [670, 70])
        XCTAssertEqual(song.notes.map(\.pitch), [116, 0])
        XCTAssertEqual(song.tracks.first, untouched)
    }

    func testResizeAndMoveRespectLoopSourceAndQuantizationHistory() throws {
        let note = MIDINote(pitch: 60, startTick: 180, durationTicks: 10, originalPitch: 61, originalTick: 178)
        var song = MIDIComposition(notes: [note])
        var loop = MIDIRegion(startTick: 100, durationTicks: 400)
        loop.loopPeriod = 100
        song.current.regionLayout = [loop]
        XCTAssertTrue(ScoreEditing.move(in: &song, ids: [note.id], ticks: 0, semitones: 2))
        XCTAssertNil(song.notes.first?.originalPitch)
        XCTAssertEqual(song.notes.first?.originalTick, 178)
        XCTAssertTrue(ScoreEditing.resize(in: &song, ids: [note.id], duration: .max))
        XCTAssertNil(song.notes.first?.originalTick)
        XCTAssertEqual(song.notes.first?.durationTicks, 20)
        XCTAssertFalse(ScoreEditing.move(in: &song, ids: [note.id], ticks: .max, semitones: 0))
        XCTAssertEqual(song.current.loopedRegions, [loop])
        let id = try XCTUnwrap(ScoreEditing.insert(into: &song, tick: 191, pitch: 64, duration: 60, velocity: 80))
        XCTAssertEqual(song.notes.first { $0.id == id }?.durationTicks, 9)
        XCTAssertEqual(song.current.expandedNotes.count, 8)
    }

    @MainActor
    func testInsertIntoRepeatIsOneUndoableChange() throws {
        var song = MIDIComposition(notes: [MIDINote(pitch: 60, startTick: 0, durationTicks: 60)])
        var first = MIDIRegion(startTick: 0, durationTicks: 360)
        first.loopPeriod = 120
        var second = MIDIRegion(startTick: 500, durationTicks: 800)
        second.loopPeriod = 400
        song.current.regionLayout = [first, second]
        let workspace = MIDIWorkspace(song)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        let id = ScoreEditing.insert(into: &workspace.composition, tick: 320, pitch: 72, duration: 90, velocity: 80)
        manager.endUndoGrouping()
        XCTAssertNotNil(id)
        let edited = workspace.composition
        XCTAssertEqual(edited.current.loopedRegions, [second])
        XCTAssertEqual(edited.notes.map(\.startTick).sorted(), [0, 120, 240, 320])
        XCTAssertEqual(edited.notes.first { $0.id == id }?.durationTicks, 40)
        manager.undo()
        XCTAssertEqual(workspace.composition, song)
        XCTAssertFalse(manager.canUndo)
        manager.redo()
        XCTAssertEqual(workspace.composition, edited)
    }

    func testInsertionRejectsUnsafeLoopExpansionBeforePublishing() {
        var song = MIDIComposition(bars: 512)
        var block = MIDIRegion(startTick: 0, durationTicks: MIDIComposition.loopEventLimit + 2)
        block.loopPeriod = 1
        song.current.regionLayout = [block]
        let original = song
        XCTAssertTrue(song.hasSafeLoopExpansion)
        XCTAssertNil(ScoreEditing.insert(into: &song, tick: 0, pitch: 60, duration: 120, velocity: 80))
        XCTAssertEqual(song, original)
    }

    func testInvalidOrStaleCommandsLeaveSongAlone() {
        let note = MIDINote(pitch: 62, startTick: 0)
        let original = MIDIComposition(notes: [note])
        var song = original
        for (tick, pitch, length, velocity) in [(-1, 60, 1, 60), (original.endTick, 60, 1, 60),
                                                (0, 128, 1, 60), (0, 60, 0, 60), (0, 60, 1, 0)] {
            XCTAssertNil(ScoreEditing.insert(into: &song, tick: tick, pitch: pitch, duration: length, velocity: velocity))
        }
        XCTAssertFalse(ScoreEditing.move(in: &song, ids: [note.id, UUID()], ticks: 40, semitones: 1))
        XCTAssertFalse(ScoreEditing.resize(in: &song, ids: [note.id], duration: .min))
        XCTAssertEqual(song, original)
    }
}
