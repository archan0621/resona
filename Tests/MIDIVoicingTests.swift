import XCTest
@testable import Resona

final class MIDIVoicingTests: XCTestCase {
    private func chord(_ pitches: [Int], at tick: Int = 0) -> [MIDINote] {
        pitches.enumerated().map { index, pitch in
            MIDINote(pitch: pitch, startTick: tick, durationTicks: 200 + index, velocity: 72 + index)
        }
    }

    func testVoicingOperationsPreserveNoteIdentityAndDynamics() throws {
        let notes = chord([60, 64, 67, 71])
        let song = MIDIComposition(notes: notes)
        let ids = Set(notes.map(\.id))
        let operations: [(MIDIVoicing, [Int])] = [
            (.up, [72, 64, 67, 71]), (.down, [60, 64, 67, 59]),
            (.open, [60, 76, 67, 83]), (.drop2, [60, 64, 55, 71])
        ]
        for (mode, target) in operations {
            let result = mode.preview(song, ids: ids)
            XCTAssertEqual(result.song.notes.map(\.pitch), target)
            XCTAssertEqual(result.song.notes.map(\.id), notes.map(\.id))
            XCTAssertEqual(result.song.notes.map(\.durationTicks), notes.map(\.durationTicks))
            XCTAssertEqual(result.song.notes.map(\.velocity), notes.map(\.velocity))
            XCTAssertEqual(result.chords.first?.after, target.sorted())
            let imported = try MIDIComposition.readMIDI(result.song.midiData())
            XCTAssertEqual(imported.notes.map(\.pitch).sorted(), target.sorted())
        }
        let wide = MIDIVoicing.open.preview(song, ids: ids).song
        XCTAssertEqual(MIDIVoicing.close.preview(wide, ids: ids).song, song)
        XCTAssertEqual(MIDIVoicing.up.preview(song, ids: []).song, song)
    }

    func testSmoothKeepsFirstChordAndMinimizesMovementPerTrack() {
        let first = chord([60, 64, 67])
        let second = chord([67, 71, 74], at: 480)
        let other = chord([48, 52, 55])
        let next = chord([67, 71, 74], at: 480)
        var song = MIDIComposition(notes: first + second)
        song.tracks.append(MIDITrack(notes: other + next, program: 24))
        let ids = Set(song.tracks.flatMap(\.notes).map(\.id))
        let result = MIDIVoicing.smooth.preview(song, ids: ids).song
        XCTAssertEqual(Array(result.tracks[0].notes.prefix(3)), first)
        XCTAssertEqual(Array(result.tracks[1].notes.prefix(3)), other)
        XCTAssertEqual(result.tracks[0].notes.suffix(3).map(\.pitch).sorted(), [59, 62, 67])
        XCTAssertEqual(result.tracks[1].notes.suffix(3).map(\.pitch).sorted(), [47, 50, 55])
    }

    func testRejectsHeldFutureAndOutOfRangeConflictsWithoutPartialEdits() {
        let notes = chord([60, 64, 67, 71], at: 120)
        let ids = Set(notes.map(\.id))
        for onset in [0, 120, 250] {
            let conflict = MIDINote(pitch: 76, startTick: onset)
            let song = MIDIComposition(notes: notes + [conflict])
            let result = MIDIVoicing.open.preview(song, ids: ids)
            XCTAssertEqual(result.song, song)
            XCTAssertEqual(result.blocked, 1)
        }
        let high = MIDIComposition(notes: chord([120, 124, 127]))
        XCTAssertEqual(MIDIVoicing.up.preview(high, ids: Set(high.notes.map(\.id))).song, high)
    }

    func testLeavesDrumsAndUnselectedRegionsUntouchedAndPreservesLoop() throws {
        let block = MIDIRegion(startTick: 0, durationTicks: 480)
        let notes = chord([60, 64, 67])
        let untouched = chord([62, 65, 69], at: 1200)
        let drums = MIDITrack(notes: chord([36, 38, 42]), drums: true)
        var song = MIDIComposition(notes: notes + untouched)
        song.current.regionLayout = [block, MIDIRegion(startTick: 1200, durationTicks: 480)]
        song.current.setLoop(block.id, until: 1060, limit: 16)
        song.tracks.append(drums)
        let ids = Set((notes + drums.notes).map(\.id))
        let result = MIDIVoicing.up.preview(song, ids: ids).song
        XCTAssertEqual(result.tracks[1], drums)
        XCTAssertEqual(result.current.regions, song.current.regions)
        XCTAssertEqual(Array(result.notes.suffix(3)), untouched)
        XCTAssertEqual(result.current.playbackNotes.filter { $0.pitch == 72 }.map(\.startTick), [0, 480, 960])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(result).data()).composition, result)
    }
}
