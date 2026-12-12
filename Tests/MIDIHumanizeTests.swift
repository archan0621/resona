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
