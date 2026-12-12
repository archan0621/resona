import XCTest
@testable import Resona

final class MIDIEraserTests: XCTestCase {
    func testScrubCrossesShortNotesInBothDirections() {
        let a = MIDINote(pitch: 60, startTick: 5, durationTicks: 1)
        let b = MIDINote(pitch: 61, startTick: 100, durationTicks: 1)
        let c = MIDINote(pitch: 62, startTick: 195, durationTicks: 1)
        let miss = MIDINote(pitch: 62, startTick: 100, durationTicks: 1)
        for reverse in [false, true] {
            var song = MIDIComposition(notes: [a, b, c, miss])
            var stroke = MIDINoteStroke(song, scope: .track, selection: [])
            XCTAssertTrue(stroke.apply(&song, tick: reverse ? 200 : 0, pitch: reverse ? 62 : 60).isEmpty)
            let ids = stroke.apply(&song, tick: reverse ? 0 : 200, pitch: reverse ? 60 : 62)
            XCTAssertEqual(ids, [a.id, b.id, c.id])
            XCTAssertEqual(song.notes, [miss])
        }
    }

    func testRepeatedPassProtectsCoveredInstrument() {
        let a = MIDINote(pitch: 60, startTick: 0)
        let b = MIDINote(pitch: 60, startTick: 0)
        var song = MIDIComposition(notes: [a])
        song.tracks.append(MIDITrack(notes: [b]))
        var stroke = MIDINoteStroke(song, scope: .project, selection: [])
        XCTAssertEqual(stroke.apply(&song, tick: 0, pitch: 60), [a.id])
        XCTAssertTrue(stroke.apply(&song, tick: 470, pitch: 60).isEmpty)
        XCTAssertTrue(stroke.apply(&song, tick: 0, pitch: 60).isEmpty)
        XCTAssertEqual(song.tracks[1].notes, [b])
        var next = MIDINoteStroke(song, scope: .project, selection: [])
        XCTAssertEqual(next.apply(&song, tick: 0, pitch: 60), [b.id])
    }

    func testSelectedGroupRespectsRegionScope() {
        let a = MIDINote(pitch: 60, startTick: 0)
        let b = MIDINote(pitch: 63, startTick: 1920)
        let c = MIDINote(pitch: 65, startTick: 120)
        var song = MIDIComposition(notes: [a, b])
        song.current.regionLayout = [MIDIRegion(start: 0, bars: 1), MIDIRegion(start: 1, bars: 1)]
        song.tracks.append(MIDITrack(notes: [c]))
        let regions = Set(song.tracks.map { RegionKey(track: $0.id, region: $0.regions[0].id) })
        var stroke = MIDINoteStroke(song, scope: .regions(regions), selection: [a.id, b.id, c.id])
        XCTAssertEqual(stroke.apply(&song, tick: 3, pitch: 60), [a.id, c.id])
        XCTAssertEqual(song.tracks.flatMap(\.notes), [b])
    }

    func testVerticalScrubPreservesEndBoundaryAndIncomingEvents() {
        let a = MIDINote(pitch: 60, startTick: 0)
        let b = MIDINote(pitch: 60, startTick: 480)
        let c = MIDINote(pitch: 61, startTick: 480)
        let incoming = MIDINote(pitch: 62, startTick: 480)
        var song = MIDIComposition(notes: [a, b, c])
        var stroke = MIDINoteStroke(song, scope: .track, selection: [])
        stroke.apply(&song, tick: 480, pitch: 59)
        song.notes.append(incoming)
        XCTAssertEqual(stroke.apply(&song, tick: 480, pitch: 65), [b.id, c.id])
        XCTAssertEqual(song.notes, [a, incoming])
    }

    func testErasingRepeatsIsolatesTouchedLoopAndKeepsOtherPasses() throws {
        let a = MIDINote(pitch: 60, startTick: 0)
        var song = MIDIComposition(bars: 4, notes: [a])
        song.current.setLoop(song.current.id, until: 7680, limit: 4)
        var stroke = MIDINoteStroke(song, scope: .track, selection: [])
        XCTAssertTrue(stroke.apply(&song, tick: 1900, pitch: 60).isEmpty)
        XCTAssertEqual(song.current.loopedRegions.count, 1)
        song.notes[0].velocity = 73
        XCTAssertEqual(stroke.apply(&song, tick: 2000, pitch: 60).count, 1)
        XCTAssertEqual(stroke.apply(&song, tick: 4000, pitch: 60).count, 1)
        XCTAssertEqual(song.notes.map(\.startTick), [0, 5760])
        XCTAssertEqual(song.notes.map(\.velocity), [73, 73])
        XCTAssertEqual(song.current.regions.first?.endTick, 7680)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }
}

extension MIDIEraserTests {
    func testMuteStrokeAcrossLayersAndMixedSelectionDoesNotDoubleToggle() throws {
        let a = MIDINote(pitch: 60, startTick: 0, durationTicks: 120)
        let b = MIDINote(pitch: 60, startTick: 240, durationTicks: 120)
        var c = MIDINote(pitch: 64, startTick: 0)
        c.isMuted = true
        var song = MIDIComposition(notes: [a, b])
        song.tracks.append(MIDITrack(notes: [c]))
        var stroke = MIDINoteStroke(song, scope: .project, selection: [a.id, c.id], action: .mute)
        XCTAssertEqual(stroke.apply(&song, tick: 10, pitch: 60), [a.id, c.id])
        XCTAssertEqual(stroke.apply(&song, tick: 300, pitch: 60), [b.id])
        XCTAssertTrue(stroke.apply(&song, tick: 0, pitch: 60).isEmpty)
        XCTAssertFalse(song.hasAudibleContent)
        XCTAssertTrue(song.tracks.flatMap(\.notes).allSatisfy(\.isMuted))
        var unmute = MIDINoteStroke(song, scope: .track, selection: [], action: .mute)
        unmute.apply(&song, tick: 60, pitch: 60)
        XCTAssertEqual(song.current.playbackNotes, [a])
        XCTAssertEqual(song.current.notes.map(\.id), [a.id, b.id])
        XCTAssertEqual(try MIDIComposition.readMIDI(song.midiData()).notes.map(\.pitch), [60])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testMuteOneRepeatKeepsOtherPassesAndControllers() throws {
        var song = MIDIComposition(bars: 3, notes: [MIDINote(pitch: 64, startTick: 20)])
        song.current.controls = [.init(tick: 20, kind: .bend, value: 1040), .init(tick: 300, kind: .bend, value: 0)]
        song.current.setLoop(song.current.id, until: 5760, limit: 3)
        let before = song.current.playbackControls
        var stroke = MIDINoteStroke(song, scope: .track, selection: [], action: .mute)
        stroke.apply(&song, tick: 2000, pitch: 64)
        XCTAssertEqual(song.current.playbackNotes.map(\.startTick), [20, 3860])
        XCTAssertEqual(song.notes.map(\.isMuted), [false, true, false])
        XCTAssertEqual(song.current.playbackControls, before)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testMutesSurviveLinkedChordRegenerationAndProjectVersioning() throws {
        var song = MIDIComposition()
        song.chords = try XCTUnwrap(ChordBlock.progression("C Dm", startingAt: 0, length: 960))
        song.addAccompaniment(.sustained)
        let key = RegionKey(track: song.current.id, region: try XCTUnwrap(song.current.regions.first?.id))
        let first = try XCTUnwrap(song.notes.first)
        song.setNotesMuted([first.id], muted: true, across: false)
        song.setRegionsMuted([key], muted: true)
        XCTAssertEqual(song.current.accompaniment, .sustained)
        song.chords = try XCTUnwrap(ChordBlock.progression("C G7", startingAt: 0, length: 960))
        XCTAssertEqual(song.current.regions.first?.isMuted, true)
        XCTAssertTrue(song.current.playbackNotes.isEmpty)
        let bytes = try MIDIProject(song).data()
        XCTAssertEqual(try MIDIProject.read(bytes).composition, song)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 9)
        json["version"] = 8
        XCTAssertThrowsError(try MIDIProject.read(JSONSerialization.data(withJSONObject: json)))
        song.setRegionsMuted([key], muted: false)
        XCTAssertEqual(song.notes.filter(\.isMuted).map(\.pitch), [first.pitch])
        XCTAssertEqual(song.current.playbackNotes.count, song.notes.count - 1)
        XCTAssertEqual(song.current.accompaniment, .sustained)
    }
}
