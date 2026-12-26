import XCTest
@testable import Resona

final class SongSectionTests: XCTestCase {
    private func song() -> MIDIComposition {
        var song = MIDIComposition(bars: 5, notes: [60,62,64,65,67].enumerated().map {
            MIDINote(pitch: $0.element, startTick: $0.offset * 1920)
        })
        song.sections = [SongSection(name: "A", start: 0, length: 1),
                         SongSection(name: "B", start: 1, length: 2),
                         SongSection(name: "C", start: 3, length: 1)]
        song.markers = [MIDIMarker(tick: 1920, name: "Verse")]
        song.projectNotes = "Take"
        song.tempoEvents = [.init(tick: 1920, bpm: 100), .init(tick: 5760, bpm: 120)]
        song.chords = [ChordBlock(chord: MIDIChord(root: 1, quality: .minor, bass: 1),
                                  startTick: 1920, durationTicks: 3840)]
        return song
    }

    func testMoveCopyAndDeleteKeepTailAndGlobalTracksAligned() throws {
        var value = song()
        let id = value.sections[1].id
        try value.editSection(.move(id, 0, copy: false))
        XCTAssertEqual(value.sections.map(\.name), ["B","A","C"])
        XCTAssertEqual(value.notes.map(\.pitch), [62,64,60,65,67])
        XCTAssertEqual(value.markers.first?.tick, 0)
        XCTAssertEqual(value.chords.first?.ticks, 0..<3840)
        XCTAssertEqual(value.bpm, 100)
        let copy = try XCTUnwrap(value.editSection(.move(id, 4, copy: true)))
        XCTAssertNotEqual(copy, id)
        XCTAssertEqual(value.notes.map(\.pitch), [62,64,60,65,62,64,67])
        XCTAssertEqual(value.markers.map(\.tick), [0, 7680])
        XCTAssertEqual(value.chords.map(\.ticks), [0..<3840,7680..<11520])
        XCTAssertEqual(value.bars, 7)
        XCTAssertEqual(Set(value.notes.map(\.id)).count, 7)
        XCTAssertEqual(value.projectNotes, "Take")
        try value.editSection(.delete(id))
        XCTAssertEqual(value.sections.map(\.start), [0,1,2])
        XCTAssertEqual(value.sections.last?.id, copy)
        XCTAssertEqual(value.notes.map(\.pitch), [60,65,62,64,67])
        XCTAssertEqual(value.notes.map(\.startTick), [0,1920,3840,5760,7680])
        XCTAssertEqual(value.bars, 5)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(value).data()).composition, value)
    }

    func testSectionLabelsDoNotRewriteEventsOrExtendPastLimit() throws {
        var value = song()
        let original = value
        let id = value.sections[0].id
        try value.editSection(.rename(id, " Pre\nChorus "))
        XCTAssertEqual(value.sections.first?.name, "Pre Chorus")
        try value.editSection(.resize(id, 2))
        XCTAssertEqual(value.sections.map(\.length), [2,1,1])
        try value.editSection(.remove(id))
        XCTAssertEqual(value.sections.map(\.length), [3,1])
        try value.editSection(.add)
        XCTAssertEqual(value.sections.last?.end, 5)
        XCTAssertEqual(value.tracks, original.tracks)
        XCTAssertEqual(value.tempoMap, original.tempoMap)
        XCTAssertEqual(value.markers, original.markers)
        XCTAssertEqual(value.chords, original.chords)
        var full = MIDIComposition(bars: 1024)
        full.sections = [SongSection(name: "Whole", start: 0, length: 1024)]
        let frozen = full
        XCTAssertThrowsError(try full.editSection(.add))
        XCTAssertThrowsError(try full.editSection(.move(full.sections[0].id, 0, copy: true)))
        XCTAssertThrowsError(try full.editSection(.delete(full.sections[0].id)))
        XCTAssertEqual(full, frozen)
    }

    func testChangesAreAtomicAndRejectImpossibleDestinations() throws {
        var value = song()
        let original = value
        let id = value.sections[1].id
        for edit in [SectionEdit.resize(id, .max), .resize(id, 0), .move(id, 2, copy: false), .remove(UUID())] {
            XCTAssertThrowsError(try value.editSection(edit))
            XCTAssertEqual(value, original)
        }
        XCTAssertFalse(SongSection.valid([.init(name: "A", start: 0, length: .max)], bars: 5))
        value.sections[0].length = 3
        XCTAssertThrowsError(try MIDIProject(value).data())
    }

    func testDeletingLastClipKeepsMixerAndEmptyAudioTracks() throws {
        var value = song()
        let empty = AudioStem(name: "Guide", bookmark: Data([1]), scoped: false, rate: 48000,
                              frames: 48000, peaks: Data([1]), regions: [], pan: -0.25, trackNotes: "Keep")
        var used = empty
        used.id = UUID()
        used.regions = [AudioRegion(startTick: 0, firstFrame: 0, endFrame: 48000)]
        value.stems = [empty, used]
        try value.editSection(.delete(value.sections[0].id))
        used.regions = []
        XCTAssertEqual(value.stems, [empty, used])
    }

    @MainActor func testSectionUndoRestoresProjectAndRedoRetainsNewIdentities() throws {
        let original = song()
        let workspace = MIDIWorkspace(original)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        try workspace.composition.editSection(.move(original.sections[0].id, 3, copy: true))
        manager.endUndoGrouping()
        let copied = workspace.composition
        manager.undo()
        XCTAssertEqual(workspace.composition, original)
        XCTAssertFalse(manager.canUndo)
        manager.redo()
        XCTAssertEqual(workspace.composition, copied)
    }
}
