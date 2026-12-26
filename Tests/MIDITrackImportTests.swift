import XCTest
@testable import Resona

final class MIDITrackImportTests: XCTestCase {
    func testDecodedFileInsertsAtExactPlayheadAndKeepsDestinationConductor() throws {
        var song = MIDIComposition(bpm: 96, bars: 1, notes: [.init(pitch: 56, startTick: 0)],
                                   meter: MIDIMeter(3, 8))
        song.markers = [.init(tick: 120, name: "Intro")]
        song.tempoEvents = [.init(tick: 240, bpm: 108)]
        song.setKey(.init(fifths: 1, minor: false), at: 0)
        let before = song
        var file = MIDIComposition(bpm: 144, bars: 1,
                                   notes: [.init(pitch: 72, startTick: 120, durationTicks: 240, velocity: 82)])
        file.current.rename("Lead")
        file.current.program = 40
        file.current.controls = [.init(tick: 0, kind: .pan, value: 34),
                                 .init(tick: 700, kind: .bend, value: -600)]
        file.markers = [.init(tick: 0, name: "Ignore")]
        let decoded = try MIDIComposition.readMIDI(file.midiData())
        let keys = try song.insertMIDITracks(decoded, at: 345)
        XCTAssertEqual(song.current, before.current)
        XCTAssertEqual(song.tempoMap, before.tempoMap)
        XCTAssertEqual(song.markers, before.markers)
        XCTAssertEqual(song.keyChanges, before.keyChanges)
        XCTAssertEqual(song.meter, before.meter)
        XCTAssertEqual(song.bars, 4)
        XCTAssertEqual(song.tracks.count, 2)
        let part = try XCTUnwrap(song.tracks.last)
        let region = try XCTUnwrap(part.regions.first)
        XCTAssertEqual(keys, [RegionKey(track: part.id, region: region.id)])
        XCTAssertEqual(region.ticks, 345..<2265)
        XCTAssertEqual(part.meter, song.meter)
        XCTAssertEqual(part.title, decoded.current.title)
        XCTAssertEqual(part.program, 40)
        XCTAssertEqual(part.sourceChannel, decoded.current.sourceChannel)
        XCTAssertEqual(part.notes.first?.startTick, 465)
        XCTAssertEqual(part.notes.first?.durationTicks, 240)
        XCTAssertEqual(part.notes.first?.velocity, 82)
        XCTAssertEqual(part.controls, [.init(tick: 345, kind: .pan, value: 34),
                                       .init(tick: 1045, kind: .bend, value: -600)])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testRepeatedInsertionCopiesAllIdentitiesAndControllerOnlyParts() throws {
        var source = MIDIComposition(bars: 1, notes: [.init(pitch: 36, startTick: 50, originalTick: 55)])
        source.current.drums = true
        source.tracks.append(MIDITrack())
        source.tracks[1].controls = [.init(tick: 1920, kind: .sustain, value: 0)]
        source.tracks.append(MIDITrack())
        var song = source
        let keys = try song.insertMIDITracks(source, at: song.endTick)
        let more = try song.insertMIDITracks(source, at: 0)
        XCTAssertEqual(keys.count, 2)
        XCTAssertTrue(keys.isDisjoint(with: more))
        XCTAssertEqual(song.tracks.count, 7)
        XCTAssertEqual(Set(song.tracks.map(\.id)).count, 7)
        XCTAssertEqual(Set(song.tracks.flatMap(\.regions).map(\.id)).count, 7)
        XCTAssertEqual(Set(song.tracks.flatMap(\.notes).map(\.id)).count, 3)
        XCTAssertTrue(song.tracks[3].drums)
        XCTAssertEqual(song.tracks[3].notes.first?.originalTick, 1975)
        XCTAssertEqual(song.tracks[4].controls.first?.tick, 3840)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testTrackLimitRejectsTheWholeFileBeforeCopying() {
        var song = MIDIComposition()
        let before = song
        var file = MIDIComposition(bars: 1)
        let part = MIDITrack(notes: [.init(pitch: 60, startTick: 0)])
        file.tracks = Array(repeating: part, count: 65534)
        XCTAssertThrowsError(try song.insertMIDITracks(file, at: 0)) { error in
            guard case MIDIComposition.ImportError.tooManyTracks = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(song, before)
    }

    func testLengthLimitsAndEmptyImportAreAtomic() throws {
        let source = MIDIComposition(bars: 1, notes: [.init(pitch: 70, startTick: 240)])
        var song = MIDIComposition(bars: 1)
        let before = song
        let lastStart = song.meter.tick(atBar: 1024) - source.endTick
        for tick in [-1, lastStart + 1, Int.max] {
            XCTAssertThrowsError(try song.insertMIDITracks(source, at: tick))
            XCTAssertEqual(song, before)
        }
        XCTAssertThrowsError(try song.insertMIDITracks(MIDIComposition(), at: 0))
        XCTAssertEqual(song, before)
        try song.insertMIDITracks(source, at: lastStart)
        XCTAssertEqual(song.bars, 1024)
        XCTAssertEqual(song.tracks.last?.regions.first?.endTick, song.endTick)
    }
}
