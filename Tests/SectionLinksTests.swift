import XCTest
@testable import Resona

final class SectionLinksTests: XCTestCase {
    private let swap = [
        SectionSlice(source: 1920..<3840, start: 0),
        SectionSlice(source: 0..<1920, start: 1920)
    ]
    private let duplicate = [
        SectionSlice(source: 0..<1920, start: 0),
        SectionSlice(source: 0..<1920, start: 1920)
    ]

    private func chord(_ tick: Int, root: Int, duration: Int = 1920) -> ChordBlock {
        ChordBlock(chord: MIDIChord(root: root, quality: .major, bass: root),
                   startTick: tick, durationTicks: duration)
    }

    func testMovedSessionStillFollowsChordsAndPreservesMutedRegion() throws {
        for role in SessionRole.allCases {
            var song = MIDIComposition(bars: 2)
            song.chords = [chord(1920, root: 2)]
            let recipe = SessionSettings(role: role)
            let arrangement = SessionArrangement(ticks: 1920..<3840, meter: .common,
                                                 chords: song.chords, settings: recipe)
            XCTAssertTrue(song.commitSession(arrangement, notes: arrangement.generate(), replace: false))
            song.current.regionLayout?[0].isMuted = true
            let original = song.current
            let target = song.arrangedChords(swap)
            var moved = try XCTUnwrap(original.arranged(swap, meter: .common))
            let before = moved.notes
            moved.restoreSectionLinks(from: original, slices: swap, chords: target)
            XCTAssertEqual(moved.session, recipe)
            XCTAssertEqual(moved.notes, before)
            XCTAssertEqual(moved.regions.first?.ticks, 0..<1920)
            XCTAssertEqual(moved.regions.first?.id, original.regions.first?.id)
            XCTAssertTrue(moved.playbackNotes.isEmpty)
            var result = MIDIComposition(bars: 2)
            result.chords = target
            result.current = moved
            try MIDIProject(result).validate()
            result.chords = [chord(0, root: 7)]
            XCTAssertEqual(result.current.session, recipe)
            XCTAssertEqual(result.notes.map(\.pitch) == before.map(\.pitch), role == .drums)
        }
    }

    func testCopiedSessionLinksOnlyWhenTheNewFillScheduleMatches() throws {
        for fills in [0.0, 0.5] {
            let recipe = SessionSettings(fills: fills)
            let arrangement = SessionArrangement(ticks: 0..<1920, meter: .common, chords: [], settings: recipe)
            var song = MIDIComposition(bars: 1)
            XCTAssertTrue(song.commitSession(arrangement, notes: arrangement.generate(), replace: false))
            var copy = try XCTUnwrap(song.current.arranged(duplicate, meter: .common))
            let before = copy
            copy.restoreSectionLinks(from: song.current, slices: duplicate, chords: [])
            if fills == 0 {
                XCTAssertEqual(copy.session, recipe)
                XCTAssertEqual(copy.notes, before.notes)
                XCTAssertEqual(copy.regions.map(\.ticks), [0..<3840])
            } else {
                XCTAssertEqual(copy, before)
                XCTAssertNil(copy.session)
            }
        }
    }

    func testProjectedAccompanimentKeepsStyleMutesAndControllerChases() throws {
        var song = MIDIComposition(bars: 2)
        song.chords = [chord(0, root: 0), chord(1920, root: 5)]
        var map = PerformanceMap(base: PlayingStyle(pattern: .pulse))
        let style = PlayingStyle(pattern: .broken, intensity: 64, complexity: .busy)
        map.set(style, in: 1920..<3840)
        song.current.perform(map, over: song.chords)
        song.current.notes[0].isMuted = true
        song.current.controls = [.init(tick: 250, kind: .modulation, value: 45)]
        let target = song.arrangedChords(swap)
        var moved = try XCTUnwrap(song.current.arranged(swap, meter: .common))
        let before = moved
        moved.restoreSectionLinks(from: song.current, slices: swap, chords: target)
        XCTAssertEqual(moved.notes, before.notes)
        XCTAssertEqual(moved.controls, before.controls)
        XCTAssertEqual(moved.playbackControls, before.playbackControls)
        XCTAssertEqual(moved.playbackNotes, before.playbackNotes)
        XCTAssertEqual(moved.accompaniment, .pulse)
        XCTAssertEqual(moved.performance?.sections, [.init(ticks: 0..<1920, style: style)])
        XCTAssertTrue(moved.matchesAccompaniment(target))
        var result = MIDIComposition(bars: 2)
        result.chords = target
        result.current = moved
        try MIDIProject(result).validate()
    }

    func testCopiedOverrideIsClippedAndRepeated() throws {
        var song = MIDIComposition(bars: 2)
        song.chords = [chord(0, root: 3), chord(1920, root: 7)]
        var map = PerformanceMap(base: PlayingStyle(pattern: .sustained))
        let style = PlayingStyle(pattern: .bass, intensity: 30)
        map.set(style, in: 960..<2880)
        song.current.perform(map, over: song.chords)
        let target = song.arrangedChords(duplicate)
        var copy = try XCTUnwrap(song.current.arranged(duplicate, meter: .common))
        let notes = copy.notes
        copy.restoreSectionLinks(from: song.current, slices: duplicate, chords: target)
        XCTAssertEqual(copy.notes, notes)
        XCTAssertEqual(copy.performance?.sections, [.init(ticks: 960..<1920, style: style),
                                                     .init(ticks: 2880..<3840, style: style)])
        XCTAssertTrue(copy.matchesAccompaniment(target))
    }

    func testCutThroughArpeggioLeavesIndependentMIDIRatherThanRestartingItsPhase() throws {
        var song = MIDIComposition(bars: 2)
        song.chords = [chord(0, root: 0, duration: 3840)]
        song.current.follow(song.chords, using: .broken)
        var moved = try XCTUnwrap(song.current.arranged(swap, meter: .common))
        let before = moved
        moved.restoreSectionLinks(from: song.current, slices: swap, chords: song.arrangedChords(swap))
        XCTAssertEqual(moved, before)
        XCTAssertNil(moved.accompaniment)
        XCTAssertNil(moved.performance)
    }
}
