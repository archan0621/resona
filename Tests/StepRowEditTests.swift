import XCTest
@testable import Resona

final class StepRowEditTests: XCTestCase {
    func testRotationsMoveStacksWithoutTouchingOtherEventsOrTracks() throws {
        var song = MIDIComposition(bars: 2, notes: [
            .init(pitch: 36, startTick: 0, durationTicks: 239, velocity: 71, originalTick: 6),
            .init(pitch: 36, startTick: 0, durationTicks: 58, velocity: 44, muted: true),
            .init(pitch: 37, startTick: 0),
            .init(pitch: 36, startTick: 1),
            .init(pitch: 36, startTick: 1920)
        ])
        song.duplicateTrack(0)
        let page = StepPage(tick: 0, division: 120, endTick: song.endTick)
        let initial = song
        StepRowEdit.rotateLeft.apply(to: &song, page: page, pitch: 36)
        XCTAssertEqual(song.tracks[0], initial.tracks[0])
        for var expected in initial.notes {
            if expected.pitch == 36 && expected.startTick == 0 {
                let original = expected.originalTick
                expected.startTick = 1800
                expected.originalTick = original.map { $0 + 1800 }
            }
            XCTAssertTrue(song.notes.contains(expected))
        }
        StepRowEdit.rotateRight.apply(to: &song, page: page, pitch: 36)
        XCTAssertEqual(Set(song.notes.map(\.id)), Set(initial.notes.map(\.id)))
        XCTAssertTrue(initial.notes.allSatisfy { song.notes.contains($0) })
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testPartialPageReverseAndFillKeepOffGridAttackAndClampGate() {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 1910, meter: MIDIMeter(3, 8))])
        var song = MIDIComposition(bars: 2, notes: [
            .init(pitch: 48, startTick: 1920, durationTicks: 280, velocity: 57),
            .init(pitch: 48, startTick: 2055, durationTicks: 20)
        ], meter: meter)
        let page = StepPage(tick: 2200, division: 120, endTick: song.endTick)
        let offGrid = song.notes[1]
        XCTAssertEqual(page.count, 6)
        StepRowEdit.reverse.apply(to: &song, page: page, pitch: 48)
        XCTAssertEqual(song.notes.last?.startTick, 2520)
        XCTAssertEqual(song.notes.last?.durationTicks, 110)
        StepRowEdit.fill.apply(to: &song, page: page, pitch: 48)
        XCTAssertEqual(song.notes.count, 7)
        XCTAssertEqual(song.notes.last?.velocity, 57)
        XCTAssertEqual(song.notes.first { $0.startTick == 2040 }?.durationTicks, 15)
        let filled = song
        StepRowEdit.fill.apply(to: &song, page: page, pitch: 48)
        XCTAssertEqual(song, filled)
        StepRowEdit.mute.apply(to: &song, page: page, pitch: 48)
        XCTAssertEqual(song.current.playbackNotes, [offGrid])
        StepRowEdit.unmute.apply(to: &song, page: page, pitch: 48)
        XCTAssertEqual(song, filled)
        StepRowEdit.clear.apply(to: &song, page: page, pitch: 48)
        XCTAssertEqual(song.notes, [offGrid])
    }

    func testEditingOneLoopPagePreservesOutsidePassesAndUnrelatedLinks() throws {
        var song = MIDIComposition(bars: 3, notes: [
            .init(pitch: 36, startTick: 0, durationTicks: 60),
            .init(pitch: 38, startTick: 30, durationTicks: 60)
        ])
        var main = MIDIRegion(startTick: 0, durationTicks: 3840)
        main.loopPeriod = 480
        var other = MIDIRegion(startTick: 3840, durationTicks: 1920)
        other.loopPeriod = 480
        song.current.regionLayout = [main, other]
        song.current.controls = [.init(tick: 50, kind: .pan, value: 27)]
        let page = StepPage(tick: 0, division: 120, endTick: song.endTick)
        let original = song
        StepRowEdit.unmute.apply(to: &song, page: page, pitch: 36)
        StepRowEdit.clear.apply(to: &song, page: page, pitch: 40)
        XCTAssertEqual(song, original)
        StepRowEdit.clear.apply(to: &song, page: page, pitch: 36)
        XCTAssertEqual(song.notes.filter { $0.pitch == 36 }.map(\.startTick), [1920, 2400, 2880, 3360])
        XCTAssertEqual(song.notes.filter { $0.pitch == 38 }.count, 8)
        XCTAssertEqual(song.current.expandedControls, original.current.expandedControls)
        XCTAssertEqual(song.current.loopedRegions, [other])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testRandomizePreservesEventIdentityStackingAndDensity() {
        var song = MIDIComposition(bars: 1, notes: [
            .init(pitch: 50, startTick: 120, durationTicks: 15, velocity: 50),
            .init(pitch: 50, startTick: 120, durationTicks: 30, velocity: 90),
            .init(pitch: 50, startTick: 840, durationTicks: 45, velocity: 110)
        ])
        let page = StepPage(tick: 0, division: 120, endTick: song.endTick)
        let initial = song.notes
        StepRowEdit.randomize.apply(to: &song, page: page, pitch: 50)
        XCTAssertNotEqual(song.notes, initial)
        XCTAssertEqual(Set(song.notes.map(\.startTick)).count, 2)
        for event in initial {
            let moved = song.notes.first { $0.id == event.id }
            XCTAssertEqual(moved?.durationTicks, event.durationTicks)
            XCTAssertEqual(moved?.velocity, event.velocity)
        }
        XCTAssertEqual(song.notes.first { $0.velocity == 50 }?.startTick,
                       song.notes.first { $0.velocity == 90 }?.startTick)
    }
}
