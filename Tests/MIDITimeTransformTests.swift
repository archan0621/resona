import XCTest
@testable import Resona

final class MIDITimeTransformTests: XCTestCase {
    func testSharedAnchorScalesPositionsLengthsAndMIDIExport() throws {
        let a = MIDINote(pitch: 60, startTick: 120, durationTicks: 240, velocity: 42)
        let b = MIDINote(pitch: 60, startTick: 360, durationTicks: 120, velocity: 99)
        let c = MIDINote(pitch: 67, startTick: 600, durationTicks: 120, velocity: 86)
        let other = MIDINote(pitch: 64, startTick: 90)
        var song = MIDIComposition(notes: [a, b, other])
        song.tracks.append(MIDITrack(notes: [c], program: 24))
        let ids: Set = [a.id, b.id, c.id]
        let fast = try MIDITimeTransform(percent: 50).preview(song, ids: ids).get()
        XCTAssertEqual(fast.notes.map(\.startTick), [120, 240, 90])
        XCTAssertEqual(fast.notes.map(\.durationTicks), [120, 60, 480])
        XCTAssertEqual(fast.tracks[1].notes[0].startTick, 360)
        XCTAssertEqual(fast.notes[2], other)
        let restored = try MIDITimeTransform(percent: 200).preview(fast, ids: ids).get()
        XCTAssertEqual(restored, song)
        let edited = try MIDITimeTransform(percent: 150).preview(song, ids: ids).get()
        XCTAssertEqual(edited.tracks.flatMap(\.notes).map(\.id), [a.id, b.id, other.id, c.id])
        XCTAssertEqual(edited.tracks.map(\.regions), song.tracks.map(\.regions))
        let midi = try MIDIComposition.readMIDI(edited.midiData())
        XCTAssertEqual(midi.tracks[0].notes.filter { $0.pitch == 60 }.map(\.durationTicks), [360, 180])
        XCTAssertEqual(midi.tracks[1].notes.first?.startTick, 840)
        XCTAssertEqual(midi.tracks[1].notes.first?.velocity, 86)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(edited).data()).composition, edited)
    }

    func testReversePositionsAndRetrogradeAreDistinctAndReversible() throws {
        let notes = [MIDINote(pitch: 60, startTick: 120, durationTicks: 120),
                     MIDINote(pitch: 64, startTick: 120, durationTicks: 240),
                     MIDINote(pitch: 67, startTick: 600, durationTicks: 360)]
        let song = MIDIComposition(notes: notes)
        let ids = Set(notes.map(\.id))
        let reverse = MIDITimeTransform(direction: .reverse)
        let attacks = try reverse.preview(song, ids: ids).get()
        XCTAssertEqual(attacks.notes.map(\.startTick), [600, 600, 120])
        XCTAssertEqual(try reverse.preview(attacks, ids: ids).get(), song)
        let retrograde = MIDITimeTransform(direction: .retrograde)
        let mirrored = try retrograde.preview(song, ids: ids).get()
        XCTAssertEqual(mirrored.notes.map(\.startTick), [840, 720, 120])
        XCTAssertEqual(try retrograde.preview(mirrored, ids: ids).get(), song)
    }

    func testRejectsSourceOverflowAndConflictsAcrossEntireEdit() throws {
        let a = MIDINote(pitch: 60, startTick: 0, durationTicks: 240)
        let b = MIDINote(pitch: 60, startTick: 360)
        let c = MIDINote(pitch: 72, startTick: 1440)
        var song = MIDIComposition(bars: 3, notes: [a, b])
        song.tracks.append(MIDITrack(notes: [c], program: 24))
        let block = song.tracks[1].id
        song.tracks[1].setLoop(block, until: 5760, limit: 3)
        let slow = MIDITimeTransform(percent: 200)
        XCTAssertEqual(slow.preview(song, ids: [a.id]), .failure(.overlap(song.current.title, 60)))
        XCTAssertEqual(slow.preview(song, ids: [a.id, b.id, c.id]), .failure(.boundary(song.tracks[1].title)))
        XCTAssertEqual(song.notes, [a, b])
        let safe = try MIDITimeTransform(percent: 50).preview(song, ids: [a.id, b.id, c.id]).get()
        XCTAssertEqual(safe.tracks[1].playbackNotes.map(\.startTick), [720, 2640, 4560])
        XCTAssertEqual(safe.tracks[1].regions, song.tracks[1].regions)
    }

    func testPreservesImplicitRegionExtentAndRejectsCollapsedRepeatedKeys() throws {
        let note = MIDINote(pitch: 60, startTick: 0, durationTicks: 3000)
        let song = MIDIComposition(bars: 2, notes: [note])
        let fast = MIDITimeTransform(percent: 25)
        let result = try fast.preview(song, ids: [note.id]).get()
        XCTAssertEqual(result.current.regions, song.current.regions)
        XCTAssertEqual(result.notes[0].durationTicks, 750)
        let events = [MIDINote(pitch: 60, startTick: 1, durationTicks: 1),
                      MIDINote(pitch: 60, startTick: 2, durationTicks: 1)]
        let dense = MIDIComposition(notes: events)
        XCTAssertEqual(fast.preview(dense, ids: Set(events.map(\.id))), .failure(.overlap(dense.current.title, 60)))
        XCTAssertEqual(fast.preview(song, ids: []), .failure(.empty))
    }
}
