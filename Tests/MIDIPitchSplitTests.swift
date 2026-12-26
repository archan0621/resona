import XCTest
@testable import Resona

final class MIDIPitchSplitTests: XCTestCase {
    func testDrumFamilySplitKeepsRegionsMixerAndControllersInAlignedTracks() throws {
        var song = MIDIComposition(bars: 3)
        var loop = MIDIRegion(startTick: 120, durationTicks: 1500)
        loop.loopPeriod = 480
        var quiet = MIDIRegion(start: 1, bars: 1)
        quiet.isMuted = true
        var drum = MIDITrack(notes: [
            MIDINote(pitch: 42, startTick: 140, durationTicks: 60),
            MIDINote(pitch: 36, startTick: 120, durationTicks: 120, velocity: 81),
            MIDINote(pitch: 46, startTick: 280, durationTicks: 60, muted: true),
            MIDINote(pitch: 38, startTick: 2400)
        ])
        drum.drums = true
        drum.regionLayout = [loop, quiet]
        drum.rename("Kit")
        drum.volume = 0.75
        drum.pan = -0.2
        drum.solo = true
        drum.equalizer = ChannelEQ()
        drum.controls = [.init(tick: 180, kind: .modulation, value: 24)]
        let first = song.current
        let last = MIDITrack()
        song.tracks += [drum, last]
        let keys = try song.splitPitches(track: 1, by: .drumFamilies)
        XCTAssertEqual(song.active, 1)
        XCTAssertEqual(song.tracks.first, first)
        XCTAssertEqual(song.tracks.last, last)
        XCTAssertEqual(song.tracks.count, 5)
        let parts = Array(song.tracks[1...3])
        XCTAssertEqual(parts.map(\.title), ["Kit · Kick", "Kit · Snares & Claps", "Kit · Hi-Hats"])
        XCTAssertEqual(parts[0].id, drum.id)
        XCTAssertEqual(parts[0].regions, drum.regions)
        XCTAssertEqual(Set(parts.map(\.id)).count, 3)
        XCTAssertEqual(Set(parts.flatMap { $0.regions.map(\.id) }).count, 6)
        XCTAssertEqual(keys.count, 6)
        XCTAssertEqual(Set(parts.flatMap { $0.notes.map(\.id) }), Set(drum.notes.map(\.id)))
        XCTAssertEqual(parts.flatMap(\.playbackNotes).map(\.startTick).sorted(),
                       drum.playbackNotes.map(\.startTick).sorted())
        XCTAssertTrue(parts[1].playbackNotes.isEmpty)
        for part in parts {
            XCTAssertTrue(part.drums && part.solo)
            XCTAssertEqual(part.volume, drum.volume)
            XCTAssertEqual(part.equalizer, drum.equalizer)
            XCTAssertEqual(part.pan, drum.pan)
            XCTAssertEqual(part.playbackControls, drum.playbackControls)
            XCTAssertEqual(part.regions.map(\.ticks), drum.regions.map(\.ticks))
            XCTAssertEqual(part.regions.first?.loopPeriod, 480)
            XCTAssertTrue(part.regions[1].isMuted)
        }
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testKeyboardSplitIncludesBoundaryInUpperPartAndPreservesWholeRegion() throws {
        var song = MIDIComposition(bars: 4, notes: [
            .init(pitch: 59, startTick: 60, originalTick: 75),
            .init(pitch: 60, startTick: 2500),
            .init(pitch: 71, startTick: 3700)
        ])
        let original = song.current
        try song.splitPitches(track: 0, by: .keyboard(at: 60))
        XCTAssertEqual(song.tracks.count, 2)
        XCTAssertEqual(song.tracks[0].notes, [original.notes[0]])
        XCTAssertEqual(song.tracks[1].notes, Array(original.notes.dropFirst()))
        for track in song.tracks {
            XCTAssertEqual(track.regions.map(\.ticks), original.regions.map(\.ticks))
        }
    }

    func testIndividualDrumsHaveDistinctNamingEvenWithLongSourceTitle() throws {
        var song = MIDIComposition(notes: [
            .init(pitch: 38, startTick: 0), .init(pitch: 36, startTick: 60), .init(pitch: 90, startTick: 120)
        ])
        song.current.drums = true
        song.current.name = String(repeating: "A", count: 128)
        try song.splitPitches(track: 0, by: .individual)
        XCTAssertEqual(song.tracks.map { $0.notes.first?.pitch }, [36, 38, 90])
        XCTAssertTrue(song.tracks[0].title.contains("Kick"))
        XCTAssertTrue(song.tracks[1].title.contains("Snare"))
        XCTAssertTrue(song.tracks[2].title.hasSuffix(MIDINote.name(90)))
        XCTAssertEqual(Set(song.tracks.map(\.title)).count, 3)
    }

    func testInvalidSplitAndExcessiveControlLoopsLeaveSongUntouched() {
        var song = MIDIComposition(bars: 140, notes: [.init(pitch: 48, startTick: 0)])
        let original = song
        XCTAssertThrowsError(try song.splitPitches(track: 0, by: .keyboard(at: 60)))
        XCTAssertThrowsError(try song.splitPitches(track: 0, by: .keyboard(at: 0)))
        XCTAssertThrowsError(try song.splitPitches(track: 0, by: .drumFamilies))
        XCTAssertThrowsError(try song.splitPitches(track: 0, by: .individual))
        XCTAssertThrowsError(try song.splitPitches(track: 1, by: .individual))
        XCTAssertEqual(song, original)
        var loop = MIDIRegion(startTick: 960, durationTicks: 255_000)
        loop.loopPeriod = 1
        song.current.notes.append(.init(pitch: 74, startTick: 0))
        song.current.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 480), loop]
        song.current.controls = [.init(tick: 960, kind: .modulation, value: 40)]
        let before = song
        XCTAssertTrue(song.hasSafeLoopExpansion)
        XCTAssertThrowsError(try song.splitPitches(track: 0, by: .individual))
        XCTAssertEqual(song, before)
    }
}
