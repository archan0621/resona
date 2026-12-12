import XCTest
@testable import Resona

final class MIDIArpeggiateTests: XCTestCase {
    private func chord(_ tick: Int, length: Int = 720) -> [MIDINote] {
        [64, 60, 67].map { MIDINote(pitch: $0, startTick: tick, durationTicks: length, velocity: $0 + 20) }
    }

    func testArpeggiateOrdersVelocitiesAndMIDIRoundTrip() throws {
        let song = MIDIComposition(notes: chord(0))
        let ids = Set(song.notes.map(\.id))
        let expected: [(MIDIArpeggiate.Order, [Int])] = [
            (.up, [60, 64, 67, 60, 64, 67]),
            (.down, [67, 64, 60, 67, 64, 60]),
            (.bounce, [60, 64, 67, 67, 64, 60]),
            (.outside, [67, 60, 64, 67, 60, 64]),
            (.played, [64, 60, 67, 64, 60, 67])
        ]
        for (order, pitches) in expected {
            let output = try MIDIArpeggiate(order: order, gate: 75).render(song, ids: ids)
            XCTAssertEqual(output.originalIDs, ids)
            XCTAssertTrue(output.ids.isDisjoint(with: ids))
            XCTAssertEqual(output.ids.count, 6)
            XCTAssertEqual(output.events.map(\.pitch), pitches)
            XCTAssertEqual(output.events.map(\.velocity), pitches.map { $0 + 20 })
            let midi = try MIDIComposition.readMIDI(output.song.midiData())
            XCTAssertEqual(midi.notes.map(\.pitch), pitches)
            XCTAssertEqual(midi.notes.map(\.startTick), [0, 120, 240, 360, 480, 600])
            XCTAssertEqual(midi.notes.map(\.durationTicks), Array(repeating: 90, count: 6))
        }
        let random = MIDIArpeggiate(order: .random)
        let first = try random.render(song, ids: ids)
        let second = try random.render(song, ids: ids)
        XCTAssertEqual(first.events.map(\.pitch), second.events.map(\.pitch))
    }

    func testArpeggiateTracksRestsAndLoopBounds() throws {
        var song = MIDIComposition(bars: 3, notes: chord(0, length: 250) + chord(250, length: 180))
        let untouched = MIDINote(pitch: 58, startTick: 0)
        song.notes.append(untouched)
        song.current.setLoop(song.current.id, until: 5760, limit: 3)
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 121, startTick: 180, durationTicks: 260)]))
        song.tracks.append(MIDITrack(notes: chord(0), drums: true))
        let ids = Set(song.tracks.flatMap(\.notes).map(\.id)).subtracting([untouched.id])
        let output = try MIDIArpeggiate(octaves: 2, gate: 100).render(song, ids: ids)
        let pattern = output.song.notes.filter { output.ids.contains($0.id) }
        XCTAssertEqual(pattern.map(\.pitch), [60, 64, 67, 60, 64])
        XCTAssertEqual(pattern.map(\.durationTicks), [120, 120, 10, 120, 60])
        XCTAssertEqual(output.song.current.regions, song.current.regions)
        XCTAssertTrue(output.song.notes.contains(untouched))
        XCTAssertEqual(output.song.current.playbackNotes.count, 18)
        XCTAssertEqual(output.song.tracks[1].notes.map(\.pitch), [121, 121, 121])
        XCTAssertEqual(output.song.tracks[2], song.tracks[2])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(output.song).data()).composition, output.song)
    }

    func testArpeggiateHeldKeysAndOctaves() throws {
        let notes = [MIDINote(pitch: 60, startTick: 0, durationTicks: 720),
                     MIDINote(pitch: 67, startTick: 120, durationTicks: 200)]
        let output = try MIDIArpeggiate(octaves: 2, gate: 100).render(MIDIComposition(notes: notes), ids: Set(notes.map(\.id)))
        XCTAssertEqual(output.events.map(\.pitch), [60, 67, 72, 72, 60, 72])
        XCTAssertEqual(output.events[1].durationTicks, 120)
    }

    func testArpeggiateNeverDiscardsSustainsAcrossRegionEdges() {
        let early = MIDINote(pitch: 60, startTick: 0, durationTicks: 120)
        let crossing = MIDINote(pitch: 67, startTick: 360, durationTicks: 300)
        var song = MIDIComposition(notes: [early, crossing])
        song.current.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 480),
                                     MIDIRegion(startTick: 480, durationTicks: 480)]
        XCTAssertThrowsError(try MIDIArpeggiate().render(song, ids: [early.id, crossing.id])) {
            XCTAssertEqual($0 as? MIDIArpeggiate.Failure, .boundary)
        }
        XCTAssertEqual(song.notes, [early, crossing])
    }

    func testArpeggiateRejectsConflictsAndExcessiveExpansion() {
        let source = MIDINote(pitch: 60, startTick: 0)
        let collision = MIDINote(pitch: 72, startTick: 120)
        let song = MIDIComposition(notes: [source, collision])
        XCTAssertThrowsError(try MIDIArpeggiate(octaves: 2).render(song, ids: [source.id])) { error in
            XCTAssertEqual(error as? MIDIArpeggiate.Failure, .conflict)
        }
        let note = MIDINote(pitch: 60, startTick: 0, durationTicks: 1024 * MIDIComposition.ticksPerBar)
        let large = MIDIComposition(bars: 1024, notes: [note])
        XCTAssertThrowsError(try MIDIArpeggiate(rate: 1).render(large, ids: [note.id])) { error in
            XCTAssertEqual(error as? MIDIArpeggiate.Failure, .tooMany)
        }
    }
}
