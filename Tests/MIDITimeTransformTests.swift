import XCTest
@testable import Resona

final class MIDITimeTransformTests: XCTestCase {
    func testSharedAnchorScalesPositionsLengthsAndMIDIExport() throws {
        let a = MIDINote(pitch: 60, startTick: 120, durationTicks: 240, velocity: 42)
        let b = MIDINote(pitch: 60, startTick: 360, durationTicks: 120, velocity: 99)
        let c = MIDINote(pitch: 67, startTick: 600, durationTicks: 120, velocity: 86)
        let other = MIDINote(pitch: 64, startTick: 90)
        var song = MIDIComposition(notes: [a, b, other])
        song.tracks.append(MIDITrack(notes: [c], program: 24))
        let ids: Set = [a.id, b.id, c.id]
        let fast = try MIDITimeTransform(percent: 50).preview(song, ids: ids).get()
        XCTAssertEqual(fast.notes.map(\.startTick), [120, 240, 90])
        XCTAssertEqual(fast.notes.map(\.durationTicks), [120, 60, 480])
        XCTAssertEqual(fast.tracks[1].notes[0].startTick, 360)
        XCTAssertEqual(fast.notes[2], other)
        let restored = try MIDITimeTransform(percent: 200).preview(fast, ids: ids).get()
        XCTAssertEqual(restored, song)
        let edited = try MIDITimeTransform(percent: 150).preview(song, ids: ids).get()
        XCTAssertEqual(edited.tracks.flatMap(\.notes).map(\.id), [a.id, b.id, other.id, c.id])
        XCTAssertEqual(edited.tracks.map(\.regions), song.tracks.map(\.regions))
        let midi = try MIDIComposition.readMIDI(edited.midiData())
        XCTAssertEqual(midi.tracks[0].notes.filter { $0.pitch == 60 }.map(\.durationTicks), [360, 180])
        XCTAssertEqual(midi.tracks[1].notes.first?.startTick, 840)
        XCTAssertEqual(midi.tracks[1].notes.first?.velocity, 86)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(edited).data()).composition, edited)
    }

    func testReversePositionsAndRetrogradeAreDistinctAndReversible() throws {
        let notes = [MIDINote(pitch: 60, startTick: 120, durationTicks: 120),
                     MIDINote(pitch: 64, startTick: 120, durationTicks: 240),
                     MIDINote(pitch: 67, startTick: 600, durationTicks: 360)]
        let song = MIDIComposition(notes: notes)
        let ids = Set(notes.map(\.id))
        let reverse = MIDITimeTransform(direction: .reverse)
        let attacks = try reverse.preview(song, ids: ids).get()
        XCTAssertEqual(attacks.notes.map(\.startTick), [600, 600, 120])
        XCTAssertEqual(try reverse.preview(attacks, ids: ids).get(), song)
        let retrograde = MIDITimeTransform(direction: .retrograde)
        let mirrored = try retrograde.preview(song, ids: ids).get()
        XCTAssertEqual(mirrored.notes.map(\.startTick), [840, 720, 120])
        XCTAssertEqual(try retrograde.preview(mirrored, ids: ids).get(), song)
    }

    func testRejectsSourceOverflowAndConflictsAcrossEntireEdit() throws {
        let a = MIDINote(pitch: 60, startTick: 0, durationTicks: 240)
        let b = MIDINote(pitch: 60, startTick: 360)
        let c = MIDINote(pitch: 72, startTick: 1440)
        var song = MIDIComposition(bars: 3, notes: [a, b])
        song.tracks.append(MIDITrack(notes: [c], program: 24))
        let block = song.tracks[1].id
        song.tracks[1].setLoop(block, until: 5760, limit: 3)
        let slow = MIDITimeTransform(percent: 200)
        XCTAssertEqual(slow.preview(song, ids: [a.id]), .failure(.overlap(song.current.title, 60)))
        XCTAssertEqual(slow.preview(song, ids: [a.id, b.id, c.id]), .failure(.boundary(song.tracks[1].title)))
        XCTAssertEqual(song.notes, [a, b])
        let safe = try MIDITimeTransform(percent: 50).preview(song, ids: [a.id, b.id, c.id]).get()
        XCTAssertEqual(safe.tracks[1].playbackNotes.map(\.startTick), [720, 2640, 4560])
        XCTAssertEqual(safe.tracks[1].regions, song.tracks[1].regions)
    }

    func testPreservesImplicitRegionExtentAndRejectsCollapsedRepeatedKeys() throws {
        let note = MIDINote(pitch: 60, startTick: 0, durationTicks: 3000)
        let song = MIDIComposition(bars: 2, notes: [note])
        let fast = MIDITimeTransform(percent: 25)
        let result = try fast.preview(song, ids: [note.id]).get()
        XCTAssertEqual(result.current.regions, song.current.regions)
        XCTAssertEqual(result.notes[0].durationTicks, 750)
        let events = [MIDINote(pitch: 60, startTick: 1, durationTicks: 1),
                      MIDINote(pitch: 60, startTick: 2, durationTicks: 1)]
        let dense = MIDIComposition(notes: events)
        XCTAssertEqual(fast.preview(dense, ids: Set(events.map(\.id))), .failure(.overlap(dense.current.title, 60)))
        XCTAssertEqual(fast.preview(song, ids: []), .failure(.empty))
    }
}

extension MIDITimeTransformTests {
    func testControlLoopsRestoreInitialValuesAndFlattenOnlyOneRegion() throws {
        var song = MIDIComposition(bars: 4, notes: [
            MIDINote(pitch: 60, startTick: 0),
            MIDINote(pitch: 65, startTick: 3840)
        ])
        let first = MIDIRegion(start: 0, bars: 1)
        let second = MIDIRegion(start: 2, bars: 1)
        song.current.regionLayout = [first, second]
        song.current.controls = [
            .init(tick: 0, kind: .modulation, value: 30),
            .init(tick: 120, kind: .bend, value: 800),
            .init(tick: 1920, kind: .bend, value: 0),
            .init(tick: 3960, kind: .modulation, value: 70)
        ]
        song.current.setLoop(first.id, until: 2100, limit: 4)
        song.current.setLoop(second.id, until: 7680, limit: 4)
        let playback = song.current.playbackControls
        XCTAssertEqual(playback.filter { $0.kind == .bend }.map(\.tick), [120, 1920, 2040, 2100])
        XCTAssertEqual(playback.filter { $0.kind == .bend }.map(\.value), [800, 0, 800, 0])
        XCTAssertEqual(playback.filter { $0.kind == .modulation }.map(\.tick), [0, 1920, 3960, 5760, 5880])
        XCTAssertEqual(playback.filter { $0.kind == .modulation }.map(\.value), [30, 30, 70, 30, 70])
        song.current.makeLoopEditable(first.id)
        XCTAssertEqual(song.current.loopedRegions.map(\.id), [second.id])
        XCTAssertEqual(song.current.playbackControls, playback)
        XCTAssertFalse(song.current.controls.contains { $0.tick == 5880 })
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testControlTransferChasesStateAndProtectsDestination() throws {
        var song = MIDIComposition(bars: 4, notes: [MIDINote(pitch: 65, startTick: 1920)])
        let source = MIDIRegion(start: 1, bars: 1)
        song.current.regionLayout = [MIDIRegion(start: 0, bars: 1), source]
        song.current.controls = [
            .init(tick: 120, kind: .modulation, value: 90),
            .init(tick: 2160, kind: .bend, value: -4096),
            .init(tick: 3840, kind: .bend, value: 0)
        ]
        var target = MIDITrack(notes: [MIDINote(pitch: 72, startTick: 0)])
        target.controls = [.init(tick: 40, kind: .bend, value: 80)]
        song.tracks.append(target)
        let id = try XCTUnwrap(song.transfer(source, from: 0, to: 1, atTick: 3840, copy: false))
        XCTAssertEqual(song.tracks[0].controls, [.init(tick: 120, kind: .modulation, value: 90)])
        XCTAssertEqual(song.current.controls, [
            .init(tick: 40, kind: .bend, value: 80),
            .init(tick: 3840, kind: .bend, value: 0),
            .init(tick: 3840, kind: .modulation, value: 90),
            .init(tick: 4080, kind: .bend, value: -4096),
            .init(tick: 5760, kind: .bend, value: 80),
            .init(tick: 5760, kind: .modulation, value: 0)
        ])
        song.current.removeRegion(id)
        XCTAssertEqual(song.current.controls, target.controls)
    }

    func testControlGroupCopyExcerptAndDelete() throws {
        var song = MIDIComposition(bars: 5, notes: [MIDINote(pitch: 60, startTick: 1920)])
        let region = MIDIRegion(start: 1, bars: 1)
        song.current.regionLayout = [region]
        song.current.controls = [.init(tick: 1920, kind: .bend, value: 1000),
                                 .init(tick: 2160, kind: .bend, value: 0)]
        song.current.setLoop(region.id, until: 5760, limit: 5)
        let key = RegionKey(track: song.current.id, region: region.id)
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: [key]))
        let clip = try XCTUnwrap(group.excerpt(in: song))
        XCTAssertEqual(clip.current.controls.map(\.tick), [0, 240, 1920, 2160])
        let copied = try XCTUnwrap(song.placeGroup(group, delta: 3840, rows: 0, copy: true))
        XCTAssertEqual(song.current.controls.map(\.tick), [1920, 2160, 5760, 6000])
        XCTAssertEqual(song.current.playbackControls.map(\.tick), [1920, 2160, 3840, 4080, 5760, 6000, 7680, 7920])
        song.removeRegions(copied)
        XCTAssertEqual(song.current.controls.map(\.tick), [1920, 2160])
        XCTAssertNotNil(song.current.placeRegion(region.id, atTick: 0, copy: false, limit: 5))
        XCTAssertEqual(song.current.controls.map(\.tick), [0, 240])
    }
}

extension MIDITimeTransformTests {
    func testRollNoteExportChasesSharedStartAndRebasesEachChannel() throws {
        let piano = MIDINote(pitch: 72, startTick: 2160, durationTicks: 240)
        let guitar = MIDINote(pitch: 64, startTick: 2400, durationTicks: 480)
        var song = MIDIComposition(bars: 4, notes: [piano, MIDINote(pitch: 50, startTick: 2400)])
        song.current.sourceChannel = 3
        song.current.controls = [
            .init(tick: 480, kind: .bend, value: -2400),
            .init(tick: 1920, kind: .modulation, value: 32),
            .init(tick: 2160, kind: .modulation, value: 55),
            .init(tick: 2280, kind: .bend, value: 0),
            .init(tick: 2880, kind: .modulation, value: 100)
        ]
        var other = MIDITrack(notes: [guitar], program: 24)
        other.sourceChannel = 8
        other.controls = [
            .init(tick: 0, kind: .modulation, value: 18),
            .init(tick: 2400, kind: .bend, value: 500),
            .init(tick: 2760, kind: .bend, value: -400),
            .init(tick: 4800, kind: .bend, value: 0)
        ]
        song.tracks.append(other)
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 44, startTick: 2160)]))
        let selected = try XCTUnwrap(RollNotes(song, ids: [piano.id, guitar.id]))
        let clip = try XCTUnwrap(selected.excerpt(in: song))
        XCTAssertEqual(clip.tracks.map { $0.notes.map(\.startTick) }, [[0], [240]])
        XCTAssertEqual(clip.tracks[0].controls, [
            .init(tick: 0, kind: .bend, value: -2400),
            .init(tick: 0, kind: .modulation, value: 55),
            .init(tick: 120, kind: .bend, value: 0)
        ])
        XCTAssertEqual(clip.tracks[1].controls, [
            .init(tick: 0, kind: .modulation, value: 18),
            .init(tick: 240, kind: .bend, value: 500),
            .init(tick: 600, kind: .bend, value: -400)
        ])
        let midi = try MIDIComposition.readMIDI(clip.midiData(endTick: selected.ticks.count))
        XCTAssertEqual(midi.tracks.map(\.sourceChannel), [3, 8])
        XCTAssertEqual(midi.tracks.map(\.controls), clip.tracks.map(\.controls))
        XCTAssertEqual(try MIDIProject.read(MIDIProject(clip).data()).composition, clip)
    }

    func testRegionExportSkipsHiddenAutomationAndChasesNextSelectedBlock() throws {
        let blocks = (0...3).map { MIDIRegion(start: $0, bars: 1) }
        var song = MIDIComposition(bars: 4, notes: blocks.map { MIDINote(pitch: 60, startTick: $0.startTick) })
        song.current.regionLayout = blocks
        song.current.controls = [
            .init(tick: 480, kind: .bend, value: 2048),
            .init(tick: 2040, kind: .modulation, value: 40),
            .init(tick: 3960, kind: .bend, value: -512),
            .init(tick: 4320, kind: .modulation, value: 62),
            .init(tick: 6000, kind: .bend, value: 0)
        ]
        let keys = Set([1, 3].map { RegionKey(track: song.current.id, region: blocks[$0].id) })
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: keys))
        let clip = try XCTUnwrap(group.excerpt(in: song))
        XCTAssertEqual(clip.notes.map(\.startTick), [0, 3840])
        XCTAssertEqual(clip.current.controls, [
            .init(tick: 0, kind: .bend, value: 2048),
            .init(tick: 120, kind: .modulation, value: 40),
            .init(tick: 1920, kind: .bend, value: 0),
            .init(tick: 1920, kind: .modulation, value: 0),
            .init(tick: 3840, kind: .bend, value: -512),
            .init(tick: 3840, kind: .modulation, value: 62),
            .init(tick: 4080, kind: .bend, value: 0)
        ])
        let midi = try MIDIComposition.readMIDI(clip.midiData(endTick: group.ticks.count))
        XCTAssertEqual(midi.current.controls, clip.current.controls)
    }
}

extension MIDITimeTransformTests {
    func testControllerOnlyRegionGroupExportsExplicitEventsAndRejectsInheritedStateAlone() throws {
        let blocks = (0...2).map { MIDIRegion(start: $0, bars: 1) }
        var song = MIDIComposition(bars: 3)
        song.current.regionLayout = blocks
        song.current.sourceChannel = 7
        song.current.controls = [
            .init(tick: 480, kind: .bend, value: 2048),
            .init(tick: 2040, kind: .modulation, value: 96),
            .init(tick: 2880, kind: .bend, value: 0)
        ]
        let empty = try XCTUnwrap(MIDIRegionGroup(song, selection: [
            RegionKey(track: song.current.id, region: blocks[2].id)
        ]))
        XCTAssertFalse(empty.hasMIDIContent)
        XCTAssertNil(empty.excerpt(in: song))

        let selected = try XCTUnwrap(MIDIRegionGroup(song, selection: [
            RegionKey(track: song.current.id, region: blocks[1].id)
        ]))
        XCTAssertTrue(selected.hasMIDIContent)
        let clip = try XCTUnwrap(selected.excerpt(in: song))
        XCTAssertTrue(clip.notes.isEmpty)
        XCTAssertEqual(clip.current.sourceChannel, 7)
        XCTAssertEqual(clip.current.controls, [
            .init(tick: 0, kind: .bend, value: 2048),
            .init(tick: 120, kind: .modulation, value: 96),
            .init(tick: 960, kind: .bend, value: 0)
        ])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(clip).data()).composition, clip)
    }
}
