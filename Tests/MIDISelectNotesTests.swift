import XCTest
@testable import Resona

final class MIDISelectNotesTests: XCTestCase {
    func testConditionsIntersectAtInclusiveBoundsAndIgnoreOtherTracks() throws {
        let a = MIDINote(pitch: 60, startTick: 0, durationTicks: 120, velocity: 42)
        let b = MIDINote(pitch: 72, startTick: 480, durationTicks: 240, velocity: 90)
        var song = MIDIComposition(notes: [a, b,
            .init(pitch: 59, startTick: 240, durationTicks: 120, velocity: 90),
            .init(pitch: 60, startTick: 600, durationTicks: 120, velocity: 41),
            .init(pitch: 60, startTick: 840, durationTicks: 241, velocity: 42),
            .init(pitch: 67, startTick: 1200, durationTicks: 240, velocity: 62)
        ])
        song.tracks.append(MIDITrack(notes: [.init(pitch: 60, startTick: 0, durationTicks: 120, velocity: 50)]))
        var rule = NoteSelectionRule(song: song)
        rule.pitch.low = "60"
        rule.pitch.high = "72"
        rule.pitchClass = 0
        rule.length.low = "120"
        rule.length.high = "240"
        rule.velocity.low = "42"
        rule.velocity.high = "90"
        XCTAssertEqual(rule.result(in: song, selected: [])?.ids, [a.id, b.id])
        rule.pitch.low = "73"
        XCTAssertNil(rule.result(in: song, selected: []))
        rule.pitch.low = "60"
        rule.velocity.high = "128"
        XCTAssertNil(rule.result(in: song, selected: []))
        rule.velocity.high = "99"
        rule.bars.low = ""
        XCTAssertNil(rule.result(in: song, selected: []))
    }

    func testBarAndBeatPredicatesUseLocalMeterAndNoteOnset() {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 1500, meter: MIDIMeter(7, 8))])
        let notes = [1499, 1500, 1739, 1740, 3179, 3180].map { MIDINote(pitch: 60, startTick: $0) }
        let song = MIDIComposition(bars: 3, notes: notes, meter: meter)
        var rule = NoteSelectionRule(song: song)
        rule.bars.low = "2"
        rule.bars.high = "2"
        rule.timing = .bar
        XCTAssertEqual(rule.result(in: song, selected: [])?.ids, [notes[1].id])
        rule.timing = .beat
        XCTAssertEqual(rule.result(in: song, selected: [])?.ids, [notes[1].id, notes[3].id])
        rule.timing = .between
        XCTAssertEqual(rule.result(in: song, selected: [])?.ids, [notes[2].id, notes[4].id])
    }

    func testSelectionActionsAndMutedLoopSources() {
        let a = MIDINote(pitch: 48, startTick: 0, muted: true)
        let b = MIDINote(pitch: 52, startTick: 480)
        let c = MIDINote(pitch: 55, startTick: 1920)
        var song = MIDIComposition(bars: 2, notes: [a, b, c])
        var loop = MIDIRegion(start: 0, bars: 1)
        loop.loopPeriod = 960
        loop.isMuted = true
        song.current.regionLayout = [loop, MIDIRegion(start: 1, bars: 1)]
        var rule = NoteSelectionRule(song: song)
        let previous: Set<UUID> = [a.id, c.id, UUID()]
        rule.mute = .muted
        XCTAssertEqual(rule.result(in: song, selected: previous)?.ids, [a.id])
        rule.mute = .region
        XCTAssertEqual(rule.result(in: song, selected: previous)?.matches, 2)
        rule.action = .add
        XCTAssertEqual(rule.result(in: song, selected: previous)?.ids, [a.id, b.id, c.id])
        rule.action = .keep
        XCTAssertEqual(rule.result(in: song, selected: previous)?.ids, [a.id])
        rule.action = .remove
        XCTAssertEqual(rule.result(in: song, selected: previous)?.ids, [c.id])
        rule.mute = .unmuted
        rule.action = .replace
        XCTAssertEqual(rule.result(in: song, selected: previous)?.ids, [b.id, c.id])
    }
}
