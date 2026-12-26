import XCTest
@testable import Resona

final class MIDIEventListTests: XCTestCase {
    func testMixedEventsRetainNoteIdentityAndControllerOrder() throws {
        var song = MIDIComposition(bars: 2, notes: [.init(pitch: 64, startTick: 480)])
        song.current.controls = [.init(tick: 0, kind: .volume, value: 100),
                                 .init(tick: 960, kind: .volume, value: 50)]
        let events = TrackEvent.events(song.current)
        XCTAssertEqual(events.map(\.tick), [0, 480, 960])
        let uuid = song.current.notes[0].id
        var note = events[1]
        note.muted = true
        note.pitch = 61
        note.value = 115
        note.tick = 600
        note.length = 123
        song.current = try note.apply(to: song.current, limit: song.endTick)
        XCTAssertEqual(song.current.notes.first?.id, uuid)
        XCTAssertTrue(song.current.notes[0].isMuted)
        XCTAssertEqual(TrackEvent.events(song.current)[1], note)
        var control = events[0]
        control.tick = 960
        XCTAssertThrowsError(try control.apply(to: song.current, limit: song.endTick))
        control.tick = 1200
        song.current = try control.apply(to: song.current, limit: song.endTick)
        XCTAssertEqual(song.current.controls.map(\.tick), [960, 1200])
        let data = try MIDIProject(song).data()
        XCTAssertEqual(try MIDIProject.read(data).composition, song)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 15)
        object["version"] = 8
        XCTAssertThrowsError(try MIDIProject.read(JSONSerialization.data(withJSONObject: object)))
    }

    func testBoundsAndLoopProtection() throws {
        var track = MIDITrack(notes: [.init(pitch: 60, startTick: 0)])
        var region = MIDIRegion(startTick: 0, durationTicks: 1920)
        region.loopPeriod = 960
        track.regionLayout = [region]
        var event = try XCTUnwrap(TrackEvent.events(track).first)
        event.tick = 1100
        XCTAssertThrowsError(try event.apply(to: track, limit: 1920))
        event.tick = 0
        event.length = .max
        XCTAssertThrowsError(try event.apply(to: track, limit: 1920))
        event.length = 300
        event.value = 0
        XCTAssertThrowsError(try event.apply(to: track, limit: 1920))
        XCTAssertTrue(try event.apply(to: track, limit: 1920, delete: true).notes.isEmpty)
    }
}
