import XCTest
@testable import Resona

final class MIDIStrumTests: XCTestCase {
    private func triad(_ tick: Int) -> [MIDINote] {
        [60, 64, 67].map { MIDINote(pitch: $0, startTick: tick, durationTicks: 480, velocity: 96) }
    }

    func testAlternateStrumAndVelocityInMIDI() throws {
        let song = MIDIComposition(notes: triad(0) + triad(480))
        let settings = MIDIStrumSettings(direction: .alternate, spread: 60, velocity: 50)
        let result = settings.strummed(song, ids: Set(song.notes.map(\.id)))
        XCTAssertEqual(result.notes.map(\.startTick), [0, 30, 60, 540, 510, 480])
        XCTAssertEqual(result.notes.map(\.velocity), [96, 121, 127, 127, 121, 96])
        XCTAssertEqual(result.notes.map(\.durationTicks), [480, 450, 420, 420, 450, 480])
        let midi = try MIDIComposition.readMIDI(result.midiData())
        XCTAssertEqual(midi.notes.map(\.pitch), [60, 64, 67, 67, 64, 60])
        XCTAssertEqual(midi.notes.map(\.startTick), [0, 30, 60, 480, 510, 540])
    }

    func testStrumDoesNotCrossLoopOrUnselectedAttack() {
        var song = MIDIComposition(bars: 2, notes: triad(1440))
        song.current.setLoop(song.current.id, until: 3840, limit: 2)
        let ids = Set(song.notes.map(\.id))
        song.notes.append(MIDINote(pitch: 64, startTick: 1480, durationTicks: 80))
        let result = MIDIStrumSettings(spread: 100, preserveEnds: false).strummed(song, ids: ids)
        XCTAssertEqual(result.current.regions, song.current.regions)
        XCTAssertEqual(result.notes.map(\.durationTicks), [480, 1, 380, 80])
        XCTAssertEqual(result.notes.last, song.notes.last)
        XCTAssertEqual(result.current.playbackNotes.count, 8)
        XCTAssertTrue(result.current.playbackNotes.allSatisfy { $0.startTick + $0.durationTicks <= 3840 })
    }

    func testStrumSeparatesTracksAndHonorsSelection() {
        var song = MIDIComposition(notes: triad(0))
        song.tracks.append(MIDITrack(notes: triad(0)))
        song.tracks.append(MIDITrack(notes: triad(0), drums: true))
        let ids = Set(song.tracks.flatMap(\.notes).map(\.id)).subtracting([song.notes[1].id])
        let settings = MIDIStrumSettings(direction: .down, spread: 80, velocity: -120, preserveEnds: false)
        let result = settings.strummed(song, ids: ids)
        XCTAssertEqual(result.notes.map(\.startTick), [80, 0, 0])
        XCTAssertEqual(result.notes.map(\.velocity), [1, 96, 96])
        XCTAssertEqual(result.tracks[1].notes.map(\.startTick), [80, 40, 0])
        XCTAssertEqual(result.tracks[1].notes.map(\.durationTicks), [480, 480, 480])
        XCTAssertEqual(result.tracks[2], song.tracks[2])
        XCTAssertEqual(settings.strummed(song, ids: [song.notes[0].id, song.tracks[1].notes[1].id]), song)
    }
}
