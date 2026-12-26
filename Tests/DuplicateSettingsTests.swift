import XCTest
@testable import Resona

final class DuplicateSettingsTests: XCTestCase {
    func testInsertsEmptyTrackWithInstrumentMixerAndRouting() throws {
        var song = MIDIComposition(bars: 4, meter: MIDIMeter(3, 4))
        let bank = SoundBankSource(id: UUID(), name: "Studio", bookmark: Data([1]), scoped: false)
        var block = MIDIRegion(startTick: 0, durationTicks: 1440)
        block.loopPeriod = 720
        var equalizer = ChannelEQ()
        equalizer.bands[3].gain = 4
        song.current = MIDITrack(
            notes: [MIDINote(pitch: 42, startTick: 120)], name: "Brushes", trackColor: .teal,
            trackNotes: "Take 1", regionLayout: [block], program: 40, drums: true, variation: 2,
            customPatch: SoundBankPatch(source: bank, msb: 120, name: "Jazz"),
            muted: true, solo: true, volume: 0.6, pan: -0.35, equalizer: equalizer,
            sourceChannel: 9, controlEvents: [.init(tick: 120, kind: .modulation, value: 75)]
        )
        song.tracks.append(MIDITrack(name: "Bass"))
        song.active = 1
        let original = song
        XCTAssertTrue(song.duplicateTrackSettings(0))
        XCTAssertEqual(song.active, 1)
        XCTAssertEqual(song.tracks.count, 3)
        XCTAssertEqual(song.tracks.first, original.tracks.first)
        XCTAssertEqual(song.tracks.last, original.tracks.last)
        let copy = song.current
        let source = original.tracks[0]
        XCTAssertNotEqual(copy.id, source.id)
        XCTAssertEqual(copy.name, source.name)
        XCTAssertEqual(copy.trackColor, source.trackColor)
        XCTAssertEqual(copy.program, source.program)
        XCTAssertTrue(copy.drums)
        XCTAssertEqual(copy.variation, source.variation)
        XCTAssertEqual(copy.customPatch, source.customPatch)
        XCTAssertEqual(copy.sourceChannel, source.sourceChannel)
        XCTAssertEqual(copy.equalizer, source.equalizer)
        XCTAssertEqual(copy.volume, source.volume)
        XCTAssertEqual(copy.pan, source.pan)
        XCTAssertTrue(copy.muted)
        XCTAssertTrue(copy.solo)
        XCTAssertEqual(copy.meter, song.meter)
        XCTAssertNil(copy.trackNotes)
        XCTAssertTrue(copy.notes.isEmpty)
        XCTAssertTrue(copy.controls.isEmpty)
        XCTAssertTrue(copy.regions.isEmpty)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)

        song.current.notes.append(MIDINote(pitch: 38, startTick: 1500))
        XCTAssertEqual(song.current.regions.map(\.ticks), [1440..<2880])
        XCTAssertEqual(song.tracks[0], source)
    }

    func testDuplicateDoesNotFollowSourceChordChangesOrImplicitBars() {
        var song = MIDIComposition(bars: 4)
        song.current.regionBars = 3
        song.duplicateTrackSettings(0)
        XCTAssertTrue(song.current.regions.isEmpty)
        XCTAssertNil(song.current.regionBars)
        song.addAccompaniment(.bass)
        let index = song.active
        song.current.performance = PerformanceMap(base: PlayingStyle(pattern: .bass, intensity: 75))
        XCTAssertNotNil(song.current.accompaniment)
        song.duplicateTrackSettings(index)
        XCTAssertNil(song.current.accompaniment)
        XCTAssertNil(song.current.performance)
        XCTAssertTrue(song.current.regions.isEmpty)
        XCTAssertEqual(song.current.program, song.tracks[index].program)
    }

    @MainActor
    func testOneUndoRestoresTheOriginalSelectionAndRedoRetainsIdentity() {
        let workspace = MIDIWorkspace(MIDIComposition())
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        let original = workspace.composition
        manager.beginUndoGrouping()
        workspace.composition.duplicateTrackSettings(0)
        manager.endUndoGrouping()
        let inserted = workspace.composition
        manager.undo()
        XCTAssertEqual(workspace.composition, original)
        XCTAssertFalse(manager.canUndo)
        manager.redo()
        XCTAssertEqual(workspace.composition, inserted)
    }

    func testStaleSourceIndexDoesNotChangeTheProject() {
        var song = MIDIComposition()
        let original = song
        XCTAssertFalse(song.duplicateTrackSettings(-1))
        XCTAssertFalse(song.duplicateTrackSettings(song.tracks.count))
        XCTAssertEqual(song, original)
    }
}
