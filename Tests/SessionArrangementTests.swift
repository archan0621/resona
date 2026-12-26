import XCTest
@testable import Resona

final class SessionArrangementTests: XCTestCase {
    func testChordChangesFollowOnlyUneditedPartsAndPreserveMutedRegion() throws {
        for role in [SessionRole.keys, .bass] {
            var song = MIDIComposition(bars: 2)
            let ticks = 0..<1920
            song.chords = [block(ticks)]
            let recipe = SessionSettings(role: role)
            let part = SessionArrangement(ticks: ticks, meter: song.meter, chords: song.chords, settings: recipe)
            XCTAssertTrue(song.commitSession(part, notes: part.generate(), replace: false))
            song.current.regionLayout?[0].isMuted = true
            let original = song.notes
            song.chords.append(block(1920..<3840))
            XCTAssertEqual(song.notes, original)
            song.chords[0] = block(ticks, root: 3)
            XCTAssertNotEqual(performance(song.notes), performance(original))
            XCTAssertTrue(song.current.regions[0].isMuted)
            song.chords = []
            XCTAssertTrue(song.notes.isEmpty)
            song = try MIDIProject.read(MIDIProject(song).data()).composition
            XCTAssertEqual(song.current.session, recipe)
            song.chords = [block(ticks)]
            XCTAssertEqual(performance(song.notes), performance(original))
            guard !song.notes.isEmpty else { return }
            song.notes[0].velocity = 1
            let edited = song.notes
            song.chords = []
            XCTAssertEqual(song.notes, edited)
        }
    }

    private func block(_ ticks: Range<Int>, root: Int = 0) -> ChordBlock {
        ChordBlock(chord: MIDIChord(root: root, quality: .minor7, bass: root),
                   startTick: ticks.lowerBound, durationTicks: ticks.count)
    }

    private func performance(_ notes: [MIDINote]) -> [[Int]] {
        notes.map { [$0.startTick, $0.pitch, $0.durationTicks, $0.velocity] }
    }

    func testMeterChangesUseDottedPulseForCompoundBarsAndResetAtNextSignature() {
        let meter = MIDIMeter(4, 4, changes: [
            .init(tick: 1920, meter: .init(6, 8)),
            .init(tick: 3360, meter: .init(3, 4))
        ])
        let ticks = 0..<4800
        let expected = [0, 480, 960, 1440, 1920, 2640, 3360, 3840, 4320]
        for role in SessionRole.allCases {
            let settings = SessionSettings(complexity: 0, fills: 0, style: .rock, role: role)
            let arrangement = SessionArrangement(ticks: ticks, meter: meter, chords: [block(ticks)], settings: settings)
            let notes = arrangement.generate()
            let pulses = Set(notes.filter { role != .drums || [36, 38].contains($0.pitch) }.map(\.startTick))
            XCTAssertEqual(pulses.sorted(), expected, role.rawValue)
            for note in notes {
                let bar = meter.range(ofBar: meter.bar(at: note.startTick))
                XCTAssertLessThanOrEqual(note.startTick + note.durationTicks, bar.upperBound)
            }
        }
    }

    func testClippedChordsAndGapsAcrossBarlineForEveryRoleAndStyle() {
        let ticks = 155..<3461
        let blocks = [block(0..<732), block(1625..<2490, root: 5), block(2710..<3840, root: 7)]
        for role in SessionRole.allCases {
            for style in SessionStyle.allCases {
                let settings = SessionSettings(intensity: 1, complexity: 1, fills: 1, swing: 1,
                                               variation: 7, style: style, role: role)
                let arrangement = SessionArrangement(ticks: ticks, meter: .common, chords: blocks, settings: settings)
                let withoutChords = SessionArrangement(ticks: ticks, meter: .common, chords: [], settings: settings)
                let notes = arrangement.generate()
                XCTAssertFalse(notes.isEmpty)
                XCTAssertEqual(performance(notes), performance(arrangement.generate()))
                for note in notes {
                    let end = note.startTick + note.durationTicks
                    XCTAssertTrue(ticks.contains(note.startTick))
                    XCTAssertGreaterThan(note.durationTicks, 0)
                    XCTAssertLessThanOrEqual(end, ticks.upperBound)
                    XCTAssertTrue((1...127).contains(note.velocity))
                    if role != .drums {
                        XCTAssertTrue(blocks.contains { $0.ticks.contains(note.startTick) && end <= $0.endTick })
                    }
                }
                if role == .drums {
                    XCTAssertEqual(performance(notes), performance(withoutChords.generate()))
                    XCTAssertTrue(notes.contains { (732..<1625).contains($0.startTick) })
                } else {
                    XCTAssertTrue(withoutChords.generate().isEmpty)
                    let starts = Set(notes.map(\.startTick))
                    XCTAssertTrue(starts.isSuperset(of: [155, 1625, 1920, 2710]))
                }
            }
        }
    }

    func testRejectsOutOfProjectRangesAndInvalidSettings() {
        let end = MIDIMeter.common.tick(atBar: 1024)
        for ticks in [0..<0, -1..<480, end..<(end + 480)] {
            XCTAssertTrue(SessionArrangement(ticks: ticks, meter: .common, chords: [], settings: .init()).generate().isEmpty)
        }
        for settings in [SessionSettings(intensity: .nan), SessionSettings(complexity: -0.1),
                         SessionSettings(fills: 1.1), SessionSettings(swing: .infinity), SessionSettings(variation: 8)] {
            XCTAssertTrue(SessionArrangement(ticks: 0..<1920, meter: .common, chords: [], settings: settings).generate().isEmpty)
        }
    }

    @MainActor
    func testUpdatePreservesRegionAndMixAndUndoesAsOneEdit() {
        for role in SessionRole.allCases {
            var song = MIDIComposition(bars: 2)
            let ticks = 240..<3600
            song.chords = [block(ticks)]
            let first = SessionArrangement(ticks: ticks, meter: song.meter, chords: song.chords,
                                           settings: SessionSettings(role: role))
            XCTAssertTrue(song.commitSession(first, notes: first.generate(), replace: false))
            song.current.rename("Edited take")
            song.current.pan = -0.25
            song.current.volume = 0.75
            let workspace = MIDIWorkspace(song)
            let undo = UndoManager()
            undo.groupsByEvent = false
            workspace.undoManager = undo
            let settings = SessionSettings(intensity: 1, complexity: 1, variation: 6, style: .soul, role: role)
            let updated = SessionArrangement(ticks: ticks, meter: song.meter, chords: song.chords, settings: settings)
            let notes = updated.generate()
            undo.beginUndoGrouping()
            XCTAssertTrue(workspace.composition.commitSession(updated, notes: notes, replace: true))
            undo.endUndoGrouping()
            let edited = workspace.composition
            XCTAssertEqual(edited.tracks.count, song.tracks.count)
            XCTAssertEqual(edited.active, song.active)
            XCTAssertEqual(edited.current.id, song.current.id)
            XCTAssertEqual(edited.current.regions, song.current.regions)
            XCTAssertEqual(edited.current.name, song.current.name)
            XCTAssertEqual(edited.current.pan, song.current.pan)
            XCTAssertEqual(edited.current.volume, song.current.volume)
            XCTAssertEqual(edited.current.session, settings)
            XCTAssertEqual(performance(edited.notes), performance(notes))
            undo.undo()
            XCTAssertEqual(workspace.composition, song)
            XCTAssertFalse(undo.canUndo)
            undo.redo()
            XCTAssertEqual(workspace.composition, edited)
        }
    }

    func testStalePreviewAndManualEditsCannotBeOverwritten() {
        var song = MIDIComposition(bars: 1)
        let ticks = 0..<song.endTick
        song.chords = [block(ticks)]
        let recipe = SessionArrangement(ticks: ticks, meter: song.meter, chords: song.chords,
                                        settings: SessionSettings(role: .bass))
        let notes = recipe.generate()
        XCTAssertTrue(song.commitSession(recipe, notes: notes, replace: false))
        let original = song
        let stale = [
            SessionArrangement(ticks: ticks, meter: .init(3, 4), chords: song.chords, settings: recipe.settings),
            SessionArrangement(ticks: ticks, meter: song.meter, chords: [], settings: recipe.settings),
            SessionArrangement(ticks: 0..<480, meter: song.meter, chords: song.chords, settings: recipe.settings),
            SessionArrangement(ticks: ticks, meter: song.meter, chords: song.chords, settings: .init(role: .keys))
        ]
        for preview in stale {
            XCTAssertFalse(song.commitSession(preview, notes: notes, replace: true))
            XCTAssertEqual(song, original)
        }
        XCTAssertFalse(song.commitSession(recipe, notes: [], replace: true))
        let hit = MIDINote(pitch: 48, startTick: 0)
        for invalid in [[hit, hit], [MIDINote(pitch: 48, startTick: Int.max)],
                        [MIDINote(pitch: 48, startTick: 1, durationTicks: Int.max)],
                        [MIDINote(pitch: 48, startTick: 0, velocity: 0)]] {
            XCTAssertFalse(song.commitSession(recipe, notes: invalid, replace: true))
            XCTAssertEqual(song, original)
        }
        guard !song.notes.isEmpty else { return XCTFail("Expected generated bass notes") }
        song.notes[0].velocity = 1
        XCTAssertNil(song.current.session)
        let manual = song
        XCTAssertFalse(song.commitSession(recipe, notes: notes, replace: true))
        XCTAssertEqual(song, manual)
    }
}
