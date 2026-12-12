import XCTest
@testable import Resona

final class MIDIStepRhythmTests: XCTestCase {
    func testDottedValuesAndThreeTripletSteps() {
        var rhythm = MIDIStepRhythm()
        XCTAssertEqual(rhythm.advance, 480)
        XCTAssertEqual(rhythm.duration, 480)
        for base in MIDIStepRhythm.bases {
            rhythm.base = base
            rhythm.division = .dotted
            XCTAssertEqual(rhythm.advance, base * 3 / 2)
            rhythm.division = .triplet
            var span = 0
            for i in 0..<3 {
                XCTAssertEqual(rhythm.tripletIndex, i)
                span += rhythm.advance
                rhythm.didAdvance()
            }
            XCTAssertEqual(span, 2 * base)
            XCTAssertEqual(rhythm.division, .straight)
            XCTAssertEqual(rhythm.advance, base)
        }
    }

    func testGateDoesNotMoveCursorAndTieKeepsSingleAttackInExport() throws {
        var song = MIDIComposition(bars: 1)
        var rhythm = MIDIStepRhythm()
        rhythm.base = 240
        rhythm.division = .dotted
        rhythm.gate = .staccato
        let ids = try XCTUnwrap(song.insertStep([60: 75, 67: 93], at: 0, length: rhythm.advance, duration: rhythm.duration))
        XCTAssertEqual(song.notes.map(\.durationTicks), [180, 180])
        XCTAssertNil(song.tieStep(at: rhythm.advance, length: 120))
        XCTAssertEqual(song.tieStep(at: rhythm.advance, length: 120, previousIDs: ids), ids)
        XCTAssertEqual(song.tieStep(at: 480, length: 240), ids)
        XCTAssertEqual(song.notes.map(\.durationTicks), [720, 720])
        XCTAssertNotNil(song.insertStep([60: 72], at: 720, length: 240, duration: 180))
        let saved = try MIDIProject.read(MIDIProject(song).data()).composition
        let midi = try MIDIComposition.readMIDI(saved.midiData())
        XCTAssertEqual(midi.notes.count, 3)
        XCTAssertEqual(midi.notes.filter { $0.pitch == 60 }.map(\.startTick), [0, 720])
        XCTAssertEqual(midi.notes.filter { $0.pitch == 60 }.map(\.durationTicks), [720, 180])
        XCTAssertEqual(midi.notes.first { $0.pitch == 67 }?.velocity, 93)
    }

    func testTieAndStepRespectNeighborsRegionsAndSongLimit() throws {
        let next = MIDINote(pitch: 64, startTick: 180, durationTicks: 60)
        var song = MIDIComposition(bars: 1, notes: [next])
        song.current.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 240),
                                     MIDIRegion(startTick: 240, durationTicks: 240)]
        let ids = try XCTUnwrap(song.insertStep([60: 84, 64: 84], at: 0, length: 120, duration: 60))
        let before = song
        XCTAssertNil(song.tieStep(at: 120, length: 120, previousIDs: ids))
        XCTAssertNil(song.tieStep(at: 240, length: 60))
        XCTAssertNil(song.insertStep([67: 88], at: 180, length: 120))
        XCTAssertNil(song.insertStep([67: 88], at: 0, length: 0))
        XCTAssertNil(song.insertStep([67: 88], at: 0, length: 120, duration: 0))
        XCTAssertNil(song.insertStep([67: 88], at: 0, length: 120, duration: 121))
        XCTAssertNil(song.tieStep(at: Int.max, length: 120))
        XCTAssertNil(song.insertStep([:], at: 1920 * 1024 - 2879, length: 2880))
        XCTAssertEqual(song, before)
        XCTAssertNotNil(song.insertStep([67: 88], at: 180, length: 120, duration: 60))
        XCTAssertNotNil(song.insertStep([:], at: 1920 * 1024 - 2880, length: 2880))
        XCTAssertEqual(song.bars, 1024)
    }

    @MainActor
    func testTieInLoopIsAtomicAndUndoRestoresLink() throws {
        var source = MIDIComposition(bars: 3, notes: [MIDINote(pitch: 60, startTick: 0),
                                                       MIDINote(pitch: 60, startTick: 720)])
        source.current.setLoop(source.current.id, until: 5760, limit: 3)
        let manager = UndoManager()
        manager.groupsByEvent = false
        let workspace = MIDIWorkspace(source)
        workspace.undoManager = manager
        XCTAssertNil(workspace.composition.tieStep(at: 2400, length: 480))
        XCTAssertFalse(manager.canUndo)
        XCTAssertEqual(workspace.composition, source)
        manager.beginUndoGrouping()
        let ids = try XCTUnwrap(workspace.composition.tieStep(at: 2400, length: 240))
        manager.endUndoGrouping()
        let edited = workspace.composition
        XCTAssertEqual(ids.count, 1)
        XCTAssertTrue(edited.current.loopedRegions.isEmpty)
        XCTAssertEqual(edited.notes.map(\.durationTicks), [480, 480, 720, 480, 480, 480])
        manager.undo()
        XCTAssertEqual(workspace.composition, source)
        manager.redo()
        XCTAssertEqual(workspace.composition, edited)
    }
}
