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
            var stroke = MIDIEraser(song, scope: .track, selection: [])
            XCTAssertTrue(stroke.erase(&song, tick: reverse ? 200 : 0, pitch: reverse ? 62 : 60).isEmpty)
            let ids = stroke.erase(&song, tick: reverse ? 0 : 200, pitch: reverse ? 60 : 62)
            XCTAssertEqual(ids, [a.id, b.id, c.id])
            XCTAssertEqual(song.notes, [miss])
        }
    }

    func testRepeatedPassProtectsCoveredInstrument() {
        let a = MIDINote(pitch: 60, startTick: 0)
        let b = MIDINote(pitch: 60, startTick: 0)
        var song = MIDIComposition(notes: [a])
        song.tracks.append(MIDITrack(notes: [b]))
        var stroke = MIDIEraser(song, scope: .project, selection: [])
        XCTAssertEqual(stroke.erase(&song, tick: 0, pitch: 60), [a.id])
        XCTAssertTrue(stroke.erase(&song, tick: 470, pitch: 60).isEmpty)
        XCTAssertTrue(stroke.erase(&song, tick: 0, pitch: 60).isEmpty)
        XCTAssertEqual(song.tracks[1].notes, [b])
        var next = MIDIEraser(song, scope: .project, selection: [])
        XCTAssertEqual(next.erase(&song, tick: 0, pitch: 60), [b.id])
    }

    func testSelectedGroupRespectsRegionScope() {
        let a = MIDINote(pitch: 60, startTick: 0)
        let b = MIDINote(pitch: 63, startTick: 1920)
        let c = MIDINote(pitch: 65, startTick: 120)
        var song = MIDIComposition(notes: [a, b])
        song.current.regionLayout = [MIDIRegion(start: 0, bars: 1), MIDIRegion(start: 1, bars: 1)]
        song.tracks.append(MIDITrack(notes: [c]))
        let regions = Set(song.tracks.map { RegionKey(track: $0.id, region: $0.regions[0].id) })
        var stroke = MIDIEraser(song, scope: .regions(regions), selection: [a.id, b.id, c.id])
        XCTAssertEqual(stroke.erase(&song, tick: 3, pitch: 60), [a.id, c.id])
        XCTAssertEqual(song.tracks.flatMap(\.notes), [b])
    }

    func testVerticalScrubPreservesEndBoundaryAndIncomingEvents() {
        let a = MIDINote(pitch: 60, startTick: 0)
        let b = MIDINote(pitch: 60, startTick: 480)
        let c = MIDINote(pitch: 61, startTick: 480)
        let incoming = MIDINote(pitch: 62, startTick: 480)
        var song = MIDIComposition(notes: [a, b, c])
        var stroke = MIDIEraser(song, scope: .track, selection: [])
        stroke.erase(&song, tick: 480, pitch: 59)
        song.notes.append(incoming)
        XCTAssertEqual(stroke.erase(&song, tick: 480, pitch: 65), [b.id, c.id])
        XCTAssertEqual(song.notes, [a, incoming])
    }

    func testErasingRepeatsIsolatesTouchedLoopAndKeepsOtherPasses() throws {
        let a = MIDINote(pitch: 60, startTick: 0)
        var song = MIDIComposition(bars: 4, notes: [a])
        song.current.setLoop(song.current.id, until: 7680, limit: 4)
        var stroke = MIDIEraser(song, scope: .track, selection: [])
        XCTAssertTrue(stroke.erase(&song, tick: 1900, pitch: 60).isEmpty)
        XCTAssertEqual(song.current.loopedRegions.count, 1)
        song.notes[0].velocity = 73
        XCTAssertEqual(stroke.erase(&song, tick: 2000, pitch: 60).count, 1)
        XCTAssertEqual(stroke.erase(&song, tick: 4000, pitch: 60).count, 1)
        XCTAssertEqual(song.notes.map(\.startTick), [0, 5760])
        XCTAssertEqual(song.notes.map(\.velocity), [73, 73])
        XCTAssertEqual(song.current.regions.first?.endTick, 7680)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }
}
