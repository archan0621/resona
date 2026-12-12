import XCTest
@testable import Resona

final class MIDIHumanizeTests: XCTestCase {
    func testStablePreviewAcrossSelectionOrderAndIndependentAmounts() {
        let notes = (0..<12).map { MIDINote(pitch: 60 + $0, startTick: 100, durationTicks: 300) }
        let source = MIDIComposition(notes: notes)
        let ids = Set(notes.map(\.id))
        var settings = MIDIHumanize()
        let preview = settings.preview(source, ids: ids)
        XCTAssertEqual(source.notes, notes)
        XCTAssertEqual(preview, settings.preview(source, ids: ids))
        XCTAssertEqual(preview.notes.first, settings.preview(source, ids: [notes[0].id]).notes.first)
        settings.velocity = 0
        let noVelocity = settings.preview(source, ids: ids)
        XCTAssertEqual(noVelocity.notes.map(\.startTick), preview.notes.map(\.startTick))
        XCTAssertEqual(noVelocity.notes.map(\.durationTicks), preview.notes.map(\.durationTicks))
        XCTAssertEqual(noVelocity.notes.map(\.velocity), notes.map(\.velocity))
        settings.seed += 1
        XCTAssertNotEqual(settings.preview(source, ids: ids), noVelocity)
        XCTAssertEqual(MIDIHumanize(timing: 0, velocity: 0, length: 0).preview(source, ids: ids), source)
        XCTAssertEqual(settings.preview(source, ids: []), source)
    }

    func testClampsToLoopSourceAndSamePitchNeighborsAcrossTracks() throws {
        let left = MIDINote(pitch: 60, startTick: 0, durationTicks: 100)
        let moving = MIDINote(pitch: 60, startTick: 105, durationTicks: 8, velocity: 1)
        let right = MIDINote(pitch: 60, startTick: 118, durationTicks: 100)
        let edge = MIDINote(pitch: 67, startTick: 1918, durationTicks: 2, velocity: 127)
        var song = MIDIComposition(bars: 3, notes: [left, moving, right])
        song.tracks.append(MIDITrack(notes: [edge], program: 24))
        let loopID = song.tracks[1].id
        song.tracks[1].setLoop(loopID, until: 5760, limit: 3)
        for seed in UInt64(1)...24 {
            let settings = MIDIHumanize(timing: 120, velocity: 64, length: 240, seed: seed)
            let result = settings.preview(song, ids: [moving.id, edge.id])
            XCTAssertEqual(result.notes[0], left)
            XCTAssertEqual(result.notes[2], right)
            let note = result.notes[1]
            XCTAssertGreaterThanOrEqual(note.startTick, 100)
            XCTAssertLessThanOrEqual(note.startTick + note.durationTicks, 118)
            XCTAssertTrue((1...127).contains(note.velocity))
            XCTAssertGreaterThan(note.durationTicks, 0)
            let loop = result.tracks[1]
            XCTAssertEqual(loop.regions, song.tracks[1].regions)
            XCTAssertEqual(loop.playbackNotes.count, 3)
            XCTAssertTrue((1...127).contains(loop.notes[0].velocity))
            XCTAssertLessThanOrEqual(loop.notes[0].startTick + loop.notes[0].durationTicks, 1920)
            XCTAssertEqual(try MIDIProject.read(MIDIProject(result).data()).composition, result)
        }
    }
}

extension MIDIHumanizeTests {
    @MainActor
    func testHumanizeRestoresQuantizedNotesInOneUndoAndRedo() throws {
        let note = MIDINote(id: try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001")),
                            pitch: 61, startTick: 594, durationTicks: 180, velocity: 78)
        var song = MIDIComposition(notes: [note])
        let selection = QuantizeSelection(notes: [note.id])
        XCTAssertEqual(song.correct(.time(TimeQuantizer(step: 120)), selection: selection), 1)
        XCTAssertEqual(song.correct(.pitch(ScaleQuantizer()), selection: selection), 1)
        XCTAssertEqual(song.notes[0].originalTick, 594)
        XCTAssertEqual(song.notes[0].originalPitch, 61)
        let workspace = MIDIWorkspace(song)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        var settings = MIDIHumanize(timing: 0, velocity: 20, length: 0, seed: 17)
        let dynamics = settings.preview(song, ids: [note.id])
        XCTAssertNotEqual(dynamics.notes[0].velocity, note.velocity)
        XCTAssertEqual(dynamics.notes[0].originalTick, 594)
        XCTAssertEqual(dynamics.notes[0].originalPitch, 61)
        settings.timing = 30
        let preview = settings.preview(song, ids: [note.id])
        XCTAssertNotEqual(preview.notes[0].startTick, 600)
        XCTAssertNil(preview.notes[0].originalTick)
        XCTAssertEqual(preview.notes[0].originalPitch, 61)
        XCTAssertEqual(preview.notes[0].id, note.id)
        XCTAssertEqual(workspace.composition, song)
        XCTAssertFalse(manager.canUndo)
        manager.beginUndoGrouping()
        workspace.composition = preview
        manager.endUndoGrouping()
        manager.undo()
        XCTAssertEqual(workspace.composition, song)
        XCTAssertFalse(manager.canUndo)
        manager.redo()
        XCTAssertEqual(workspace.composition, preview)
        XCTAssertFalse(manager.canRedo)
    }

    func testHumanizePartialLoopAndClippedRegionInExport() throws {
        let piano = MIDINote(id: try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001")),
                             pitch: 60, startTick: 600, durationTicks: 180, velocity: 78)
        let guitar = MIDINote(id: try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000002")),
                              pitch: 60, startTick: 240, durationTicks: 80, velocity: 99)
        let other = MIDINote(pitch: 65, startTick: 340, durationTicks: 105)
        var song = MIDIComposition(bars: 1, notes: [piano])
        let block = MIDIRegion(startTick: 480, durationTicks: 480)
        song.current.regionLayout = [block]
        song.current.setLoop(block.id, until: 1630, limit: 1)
        song.tracks.append(MIDITrack(notes: [guitar, other],
                                     regionLayout: [MIDIRegion(startTick: 240, durationTicks: 90),
                                                    MIDIRegion(startTick: 340, durationTicks: 180)], program: 24))
        let settings = MIDIHumanize(timing: 30, velocity: 20, length: 30, seed: 17)
        let result = settings.preview(song, ids: [piano.id, guitar.id])
        XCTAssertEqual(result.tracks.map(\.regions), song.tracks.map(\.regions))
        XCTAssertEqual(result.tracks.map(\.id), song.tracks.map(\.id))
        XCTAssertEqual(result.tracks.flatMap(\.notes).map(\.id), [piano.id, guitar.id, other.id])
        XCTAssertEqual(result.tracks[1].notes[1], other)
        XCTAssertEqual(result.tracks[1].notes[0].startTick, 240)
        XCTAssertEqual(result.tracks[1].notes[0].durationTicks, 90)
        let repeated = result.current.playbackNotes
        XCTAssertEqual(repeated.count, 3)
        let last = try XCTUnwrap(repeated.last)
        XCTAssertEqual(last.startTick + last.durationTicks, 1630)
        XCTAssertLessThan(last.durationTicks, result.notes[0].durationTicks)
        let imported = try MIDIComposition.readMIDI(result.midiData())
        XCTAssertEqual(imported.tracks.map(\.program), [0, 24])
        for (rendered, expected) in zip(imported.tracks, result.tracks) {
            let events = expected.playbackNotes
            XCTAssertEqual(rendered.notes.map(\.startTick), events.map(\.startTick))
            XCTAssertEqual(rendered.notes.map(\.durationTicks), events.map(\.durationTicks))
            XCTAssertEqual(rendered.notes.map(\.pitch), events.map(\.pitch))
            XCTAssertEqual(rendered.notes.map(\.velocity), events.map(\.velocity))
        }
    }
}

extension MIDIHumanizeTests {
    func testAuditionCycleContainsBothVariationsAndIsolatesSelection() throws {
        let a = MIDINote(pitch: 65, startTick: 480, durationTicks: 240)
        let b = MIDINote(pitch: 69, startTick: 720, durationTicks: 240)
        let hidden = MIDINote(pitch: 48, startTick: 1800, durationTicks: 60)
        var song = MIDIComposition(notes: [a, hidden])
        song.current.muted = true
        song.tracks.append(MIDITrack(notes: [b], program: 24, volume: 0.6))
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 71, startTick: 0)], solo: true))
        song.active = 2
        var edited = song
        edited.notes = []
        edited.tracks[0].notes[0].startTick -= 10
        edited.tracks[1].notes[0].durationTicks += 10
        XCTAssertNil(MIDITransformLoop(original: song, preview: edited, ids: []))
        let loop = try XCTUnwrap(MIDITransformLoop(original: song, preview: edited, ids: [a.id, b.id]))
        XCTAssertEqual(loop.cycle, 0..<1440)
        for mix in [loop.original, loop.preview] {
            XCTAssertEqual(mix.tracks.map(\.program), [0, 24])
            XCTAssertEqual(mix.audibleTracks.flatMap(\.notes).map(\.id), [a.id, b.id])
            XCTAssertEqual(mix.active, 0)
            XCTAssertEqual(mix.tracks[1].volume, 0.6)
        }
        XCTAssertEqual(loop.original.notes, [a])
        XCTAssertEqual(loop.preview.notes, [edited.tracks[0].notes[0]])
        XCTAssertTrue(song.current.solo)
        XCTAssertTrue(song.tracks[0].muted)
    }
}
