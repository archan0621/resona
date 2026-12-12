import XCTest
@testable import Resona

final class MIDITimeTransformTests: XCTestCase {
    func testBouncePrioritizesAvailableRangesAndOnlyAddsTailToWholeProject() throws {
        let song = MIDIComposition(bpm: 120, bars: 4)
        let ranges = [100..<200, 250..<300, 480..<960, 1920..<3840]
        let order: [BounceRequest.Scope] = [.cycle, .selection, .regions, .marker, .project]
        for index in order.indices {
            let request = BounceRequest(song: song, title: "Mix", cycle: index == 0 ? ranges[0] : 0..<0,
                                        selection: index <= 1 ? ranges[1] : nil,
                                        regions: index <= 2 ? ranges[2] : nil,
                                        marker: index <= 3 ? ranges[3] : nil, mastering: false)
            var choice = request.initial
            XCTAssertEqual(choice.scope, order[index])
            let plan = try request.plan(choice)
            XCTAssertEqual(plan.range, index < ranges.count ? ranges[index] : nil)
            XCTAssertEqual(plan.tail, choice.scope == .project)
            XCTAssertNil(plan.warning)
            choice.scope = .project
            XCTAssertEqual(try request.plan(choice).frames, 9 * 44_100)
            choice.includeTail = false
            XCTAssertEqual(try request.plan(choice).frames, 8 * 44_100)
        }
    }

    func testBounceCustomBarsIncludeLastBarAndHonorShortenedBarAndTempoChange() throws {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 3000, meter: MIDIMeter(7, 8))])
        var song = MIDIComposition(bpm: 120, bars: 5, meter: meter)
        song.tempoEvents = [.init(tick: 3000, bpm: 60)]
        let request = BounceRequest(song: song, title: "Mix", cycle: nil, selection: 2000..<4680,
                                    regions: nil, marker: nil, mastering: true)
        var choice = request.initial
        XCTAssertEqual(try request.plan(choice).range, 2000..<4680)
        choice.scope = .custom
        XCTAssertEqual(choice.first, "2")
        XCTAssertEqual(choice.last, "3")
        let plan = try request.plan(choice)
        XCTAssertEqual(plan.range, 1920..<4680)
        XCTAssertFalse(plan.tail)
        XCTAssertNil(plan.warning)
        choice.first = "3"
        XCTAssertEqual(try request.plan(choice).frames, 154_350)
        choice.first = "4"
        XCTAssertThrowsError(try request.plan(choice))
        choice.last = "6"
        XCTAssertThrowsError(try request.plan(choice))
        choice.first = ""
        XCTAssertThrowsError(try request.plan(choice))
    }

    func testBouncePreflightsShortAndLongMasteringInputsWithoutRestrictingWAVExport() throws {
        let song = MIDIComposition(bpm: 120, bars: 272)
        let request = BounceRequest(song: song, title: "Mix", cycle: 0..<479, selection: 0..<480,
                                    regions: nil, marker: nil, mastering: true)
        var choice = request.initial
        XCTAssertNotNil(try request.plan(choice).warning)
        choice.scope = .selection
        XCTAssertNil(try request.plan(choice).warning)
        choice.scope = .project
        XCTAssertNotNil(try request.plan(choice).warning)
        choice.includeTail = false
        XCTAssertNil(try request.plan(choice).warning)
        let export = BounceRequest(song: song, title: "Mix", cycle: nil, selection: nil,
                                   regions: nil, marker: nil, mastering: false)
        XCTAssertNil(try export.plan(export.initial).warning)
    }

    func testTempoNoOpInsideSingleRampSamplePreservesAuthoredHandles() {
        var song = MIDIComposition(bpm: 120, bars: 101)
        let curve = MIDITempoCurve(bend: 0, division: 128)
        song.tempoEvents = [.init(tick: 192000, bpm: 180, curve: curve)]
        let original = song
        XCTAssertEqual(song.tempoMap.microseconds(at: 96000), 400000)
        XCTAssertTrue(song.applyTempo(.constant(150), in: 96000..<96015))
        XCTAssertEqual(song.tempoEvents.count, 1)
        XCTAssertEqual(song.tempoEvents.last, original.tempoEvents.last)
        XCTAssertTrue(song.applyTempo(.average, in: 96018..<96025))
        XCTAssertEqual(song.tempoEvents.count, 1)
        XCTAssertEqual(song.tempoEvents.last, original.tempoEvents.last)
        XCTAssertTrue(song.applyTempo(.average, in: 191999..<192000))
        XCTAssertEqual(song.tempoEvents.count, 1)
        XCTAssertEqual(song.tempoEvents.last, original.tempoEvents.last)
    }

    func testTempoMatchingOuterValuesStillEditsInteriorWithoutRedundantRestore() {
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.tempoEvents = [.init(tick: 480, bpm: 150), .init(tick: 720, bpm: 120)]
        var averaged = song
        XCTAssertTrue(averaged.applyTempo(.average, in: 0..<960))
        XCTAssertEqual(averaged.tempoMap.microseconds(at: 0), 475000)
        XCTAssertEqual(averaged.tempoMap.microseconds(at: 960), 500000)
        XCTAssertTrue(song.applyTempo(.constant(120), in: 0..<960))
        XCTAssertTrue(song.tempoEvents.isEmpty)
    }

    func testTempoRestoreKeepsExistingAnchorForFollowingRamp() {
        var song = MIDIComposition(bpm: 80, bars: 1)
        song.tempoEvents = [.init(tick: 960, bpm: 120), .init(tick: 1680, bpm: 160, curve: .init())]
        let original = song
        XCTAssertTrue(song.applyTempo(.constant(120), in: 0..<960))
        XCTAssertEqual(song.tempoEvents, original.tempoEvents)
        XCTAssertEqual(song.tempoMap.microseconds(at: 1200), original.tempoMap.microseconds(at: 1200))
    }

    func testTempoOperationAveragePreservesElapsedTimeAndFractionalOpening() {
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.tempoEvents = [.init(tick: 480, bpm: 90), .init(tick: 1440, bpm: 135)]
        let before = song.duration
        XCTAssertTrue(song.applyTempo(.average, in: 0..<960))
        // Half a second plus two thirds over two quarters, rounded to the nearest microsecond.
        XCTAssertEqual(song.bpm, 103)
        XCTAssertEqual(song.tempoEvents, [.init(tick: 0, microseconds: 583333),
                                         .init(tick: 960, bpm: 90), .init(tick: 1440, bpm: 135)])
        XCTAssertEqual(song.duration, before, accuracy: 0.000001)
        XCTAssertTrue(song.applyTempo(.constant(100), in: 0..<song.endTick))
        XCTAssertEqual(song.bpm, 100)
        XCTAssertTrue(song.tempoEvents.isEmpty)
    }

    func testTempoConstantPreservesPartialRampsOutsideSelectionAndUnrelatedHandles() throws {
        let curve = MIDITempoCurve(bend: 0.75, division: 32)
        var song = MIDIComposition(bpm: 90, bars: 2)
        song.tempoEvents = [
            .init(tick: 960, bpm: 150, curve: curve), .init(tick: 1920, bpm: 120),
            .init(tick: 2880, bpm: 80, curve: curve), .init(tick: 3600, bpm: 110, curve: curve)
        ]
        let before = song
        let selection = 403..<2255
        XCTAssertTrue(song.applyTempo(.constant(100), in: selection))
        for tick in 0..<song.endTick {
            let expected = selection.contains(tick) ? 600000 : before.tempoMap.microseconds(at: tick)
            XCTAssertEqual(song.tempoMap.microseconds(at: tick), expected, "Tick \(tick)")
        }
        XCTAssertEqual(song.tempoEvents.last, before.tempoEvents.last)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testTempoRampReturnsToOriginalOrContinuesUntilNextPoint() {
        let curve = MIDITempoCurve(bend: -0.5, division: 64)
        var source = MIDIComposition(bpm: 120, bars: 1)
        source.tempoEvents = [.init(tick: 720, bpm: 105), .init(tick: 960, bpm: 110),
                              .init(tick: 1440, bpm: 130, curve: curve)]
        for continuing in [true, false] {
            var song = source
            let operation = MIDITempoOperation.ramp(start: 80, end: 160, curve: curve, continueTempo: continuing)
            XCTAssertTrue(song.applyTempo(operation, in: 480..<960))
            XCTAssertEqual(song.tempoMap.bpm(at: 479), 120)
            XCTAssertEqual(song.tempoMap.bpm(at: 480), 80)
            XCTAssertEqual(song.tempoEvents[1], .init(tick: continuing ? 960 : 959, bpm: 160, curve: curve))
            XCTAssertEqual(song.tempoMap.bpm(at: 960), continuing ? 160 : 110)
            XCTAssertEqual(song.tempoMap.bpm(at: 1439), continuing ? 160 : source.tempoMap.bpm(at: 1439))
            XCTAssertEqual(song.tempoMap.bpm(at: 1440), 130)
            XCTAssertTrue(song.applyTempo(operation, in: 0..<1920))
            XCTAssertEqual(song.tempoEvents, [.init(tick: 1919, bpm: 160, curve: curve)])
        }
    }

    func testTempoScalePreservesInternalCurveAndRejectsInvalidOutputAtomically() {
        let curve = MIDITempoCurve(bend: 0.5, division: 16)
        var song = MIDIComposition(bpm: 80, bars: 1)
        song.tempoEvents = [.init(tick: 960, bpm: 120, curve: curve), .init(tick: 1440, bpm: 150)]
        XCTAssertTrue(song.applyTempo(.scale(percent: 125), in: 0..<1200))
        XCTAssertEqual(song.bpm, 100)
        XCTAssertEqual(song.tempoEvents, [.init(tick: 960, bpm: 150, curve: curve),
                                         .init(tick: 1200, bpm: 120), .init(tick: 1440, bpm: 150)])
        let before = song
        XCTAssertTrue(song.applyTempo(.scale(percent: 100), in: 20..<1000))
        XCTAssertFalse(song.applyTempo(.scale(percent: 0), in: 20..<1000))
        XCTAssertFalse(song.applyTempo(.scale(percent: 800), in: 0..<1200))
        XCTAssertFalse(song.applyTempo(.average, in: 30..<30))
        XCTAssertFalse(song.applyTempo(.constant(120), in: -1..<240))
        XCTAssertFalse(song.applyTempo(.constant(120), in: 0..<1921))
        XCTAssertFalse(song.applyTempo(.ramp(start: 100, end: 150, curve: curve, continueTempo: false), in: 2..<3))
        XCTAssertEqual(song, before)
    }

    func testTempoOperationCannotExtendAudioBeyondLastBar() {
        var song = MIDIComposition(bpm: 120, bars: 1024)
        let start = song.endTick - 1920
        let region = AudioRegion(startTick: start, firstFrame: 0, endFrame: 96000)
        song.stems = [AudioStem(name: "Guide", bookmark: Data([1]), scoped: false, rate: 48000,
                                frames: 96000, peaks: Data([0]), regions: [region])]
        let original = song
        XCTAssertFalse(song.applyTempo(.constant(240), in: start..<song.endTick))
        XCTAssertEqual(song, original)
    }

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

extension MIDITimeTransformTests {
    func testRegionMuteLegacyCodingAndLinkedAccompaniment() throws {
        var block = MIDIRegion(start: 0, bars: 1)
        let legacy = try JSONEncoder().encode(block)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("muted"))
        XCTAssertFalse(try JSONDecoder().decode(MIDIRegion.self, from: legacy).isMuted)
        block.isMuted = true
        let data = try JSONEncoder().encode(block)
        XCTAssertEqual(try JSONDecoder().decode(MIDIRegion.self, from: data), block)
        var song = MIDIComposition(notes: [MIDINote(pitch: 60, startTick: 0)])
        let initial = song
        let key = RegionKey(track: song.current.id, region: song.current.id)
        song.setRegionsMuted([key], muted: true)
        XCTAssertTrue(song.current.regions[0].isMuted)
        song.setRegionsMuted([key], muted: false)
        XCTAssertEqual(song, initial)

        song.chords = try XCTUnwrap(ChordBlock.progression("C Dm", startingAt: 0, length: 960))
        song.addAccompaniment(.pulse)
        let linked = RegionKey(track: song.current.id, region: song.current.regions[0].id)
        song.setRegionsMuted([linked], muted: true)
        XCTAssertEqual(song.current.accompaniment, .pulse)
        song.chords = try XCTUnwrap(ChordBlock.progression("G Am", startingAt: 0, length: 960))
        XCTAssertTrue(song.current.regions[0].isMuted)
        XCTAssertFalse(song.notes.isEmpty)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testRegionMuteSurvivesFlattenSplitCopyAndMoveWithoutLosingEvents() throws {
        var song = MIDIComposition(bars: 6, notes: [MIDINote(pitch: 60, startTick: 0)])
        song.current.controls = [.init(tick: 0, kind: .bend, value: 900),
                                 .init(tick: 360, kind: .bend, value: 0)]
        let key = RegionKey(track: song.current.id, region: song.current.id)
        song.current.setLoop(key.region, until: 3840, limit: 6)
        song.setRegionsMuted([key], muted: true)
        song.current.makeLoopEditable(key.region)
        XCTAssertEqual(song.current.controls.map(\.tick), [0, 360, 1920, 2280])
        XCTAssertEqual(song.notes.map(\.startTick), [0, 1920])
        let split = try XCTUnwrap(song.current.splitRegion(atTick: 240))
        XCTAssertTrue(song.current.regions.allSatisfy(\.isMuted))
        let right = RegionKey(track: song.current.id, region: split)
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: [right]))
        XCTAssertFalse(group.hasMIDIContent)
        XCTAssertNil(group.excerpt(in: song))
        let copies = try XCTUnwrap(song.placeGroup(group, delta: 3840, rows: 0, copy: true))
        let copy = try XCTUnwrap(song.current.regions.first { $0.id == copies.first?.region })
        XCTAssertTrue(copy.isMuted)
        song.tracks.append(MIDITrack())
        let moved = try XCTUnwrap(song.transfer(copy, from: 0, to: 1, at: 0, copy: false))
        XCTAssertTrue(song.current.regions[0].isMuted)
        XCTAssertEqual(song.notes.map(\.startTick), [0, 1680])
        XCTAssertEqual(song.current.controls.first, .init(tick: 0, kind: .bend, value: 900))
        song.setRegionsMuted([RegionKey(track: song.current.id, region: moved)], muted: false)
        XCTAssertEqual(song.current.playbackNotes.count, 2)
        XCTAssertEqual(song.current.playbackControls.first?.value, 900)
    }

    func testMixedRegionExportRetainsRestsButOmitsMutedNotesAndControls() throws {
        let blocks = [MIDIRegion(start: 0, bars: 1), MIDIRegion(start: 1, bars: 1)]
        var song = MIDIComposition(bars: 2, notes: [
            MIDINote(pitch: 60, startTick: 0),
            MIDINote(pitch: 64, startTick: 1920),
            MIDINote(pitch: 67, startTick: 1920)
        ])
        song.current.regionLayout = blocks
        song.notes[2].isMuted = true
        song.current.controls = [.init(tick: 120, kind: .bend, value: 1024),
                                 .init(tick: 2000, kind: .modulation, value: 64)]
        let keys = blocks.map { RegionKey(track: song.current.id, region: $0.id) }
        song.setRegionsMuted([keys[0]], muted: true)
        let selected = try XCTUnwrap(MIDIRegionGroup(song, selection: Set(keys)))
        XCTAssertTrue(selected.hasMIDIContent)
        let clip = try XCTUnwrap(selected.excerpt(in: song))
        XCTAssertEqual(clip.notes.map(\.pitch), [64])
        XCTAssertEqual(clip.notes.first?.startTick, 1920)
        XCTAssertFalse(clip.current.controls.contains { $0.kind == .bend && $0.value != 0 })
        XCTAssertTrue(clip.current.controls.contains(.init(tick: 2000, kind: .modulation, value: 64)))
        let midi = try MIDIComposition.readMIDI(clip.midiData(endTick: selected.ticks.count))
        XCTAssertEqual(midi.notes.map(\.pitch), [64])
        XCTAssertEqual(midi.notes.first?.startTick, 1920)
    }
}

extension MIDITimeTransformTests {
    func testJoinRegionsFlattensOnlySelectedLoopsAndRetainsMutedExpression() throws {
        let first = MIDIRegion(start: 0, bars: 1)
        let second = MIDIRegion(start: 3, bars: 1)
        let untouched = MIDIRegion(start: 4, bars: 1)
        var song = MIDIComposition(bars: 6, notes: [
            MIDINote(pitch: 60, startTick: 0),
            MIDINote(pitch: 64, startTick: 5760),
            MIDINote(pitch: 67, startTick: 7680)
        ])
        song.current.regionLayout = [first, second, untouched]
        song.current.controls = [
            .init(tick: 120, kind: .bend, value: 900), .init(tick: 360, kind: .bend, value: 0),
            .init(tick: 5760, kind: .modulation, value: 77), .init(tick: 6000, kind: .modulation, value: 0)
        ]
        song.current.setLoop(first.id, until: 3840, limit: 6)
        song.current.setLoop(untouched.id, until: 11520, limit: 6)
        let keys = [first, second].map { RegionKey(track: song.current.id, region: $0.id) }
        song.setRegionsMuted(Set(keys), muted: true)
        let original = song.current
        XCTAssertTrue(song.canJoinRegions(Set(keys)))
        let selection = try XCTUnwrap(song.joinRegions(Set(keys)))
        XCTAssertEqual(selection, [keys[0]])
        XCTAssertEqual(song.current.regions.count, 2)
        XCTAssertTrue(song.current.regions[0].isMuted)
        XCTAssertEqual(song.current.regions[0].ticks, 0..<7680)
        XCTAssertEqual(song.current.loopedRegions.map(\.id), [untouched.id])
        XCTAssertEqual(song.current.controls, original.expandedControls)
        XCTAssertEqual(song.current.playbackNotes.map(\.startTick), [7680, 9600])
        song.setRegionsMuted(selection, muted: false)
        XCTAssertEqual(song.current.playbackNotes.map(\.startTick), [0, 1920, 5760, 7680, 9600])
        XCTAssertEqual(song.current.playbackControls, original.expandedControls)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testJoinRegionsIsAtomicAcrossTracksAndRejectsMixedMuteStates() throws {
        var song = MIDIComposition(bars: 3)
        song.tracks.append(MIDITrack())
        for index in song.tracks.indices {
            song.tracks[index].regionLayout = (0...2).map { MIDIRegion(start: $0, bars: 1) }
        }
        let keys = song.tracks.map { part in part.regions.map { RegionKey(track: part.id, region: $0.id) } }
        let original = song
        let gapped: Set = [keys[0][0], keys[0][1], keys[1][0], keys[1][2]]
        XCTAssertFalse(song.canJoinRegions(gapped))
        XCTAssertNil(song.joinRegions(gapped))
        XCTAssertEqual(song, original)
        let valid: Set = [keys[0][0], keys[0][1], keys[1][0], keys[1][1]]
        song.setRegionsMuted([keys[1][1]], muted: true)
        let mixed = song
        XCTAssertNil(song.joinRegions(valid))
        XCTAssertEqual(song, mixed)
        song.setRegionsMuted([keys[1][0]], muted: true)
        let joined = try XCTUnwrap(song.joinRegions(valid))
        XCTAssertEqual(joined, [keys[0][0], keys[1][0]])
        XCTAssertEqual(song.tracks.map { $0.regions.count }, [2, 2])
        XCTAssertTrue(song.tracks[1].regions[0].isMuted)
        XCTAssertFalse(song.tracks[0].regions[0].isMuted)
    }
}

extension MIDITimeTransformTests {
    func testRegionSoloFollowIsTransientAndOverridesTrackSolos() {
        let regions = [MIDIRegion(start: 0, bars: 1), MIDIRegion(start: 1, bars: 1)]
        var song = MIDIComposition(bars: 2, notes: [
            MIDINote(pitch: 60, startTick: 0), MIDINote(pitch: 64, startTick: 1920)
        ])
        song.current.regionLayout = regions
        song.current.controls = [.init(tick: 120, kind: .bend, value: 900)]
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 72, startTick: 0)], solo: true))
        song.stems = [AudioStem(name: "Guide", bookmark: Data([0]), scoped: false, rate: 48000,
                                frames: 48000, peaks: Data([0]), regions: [], solo: true)]
        let first = RegionKey(track: song.current.id, region: regions[0].id)
        let second = RegionKey(track: song.current.id, region: regions[1].id)
        let implicit = RegionKey(track: song.tracks[1].id, region: song.tracks[1].id)
        let original = song
        var solo = MIDIRegionSolo()
        XCTAssertEqual(solo.monitoring(song, selection: [first]), song)
        solo.toggle(lock: false, selection: [first])
        XCTAssertEqual(solo.mode, .follow)
        let firstMix = solo.monitoring(song, selection: [first])
        XCTAssertFalse(firstMix.soloing)
        XCTAssertTrue(firstMix.stems[0].muted)
        XCTAssertTrue(firstMix.tracks[1].muted)
        XCTAssertEqual(firstMix.current.playbackNotes.map(\.pitch), [60])
        XCTAssertEqual(firstMix.current.playbackControls, song.current.controls)
        let otherMix = solo.monitoring(song, selection: [second, implicit])
        XCTAssertEqual(otherMix.current.playbackNotes.map(\.pitch), [64])
        XCTAssertTrue(otherMix.current.playbackControls.isEmpty)
        XCTAssertFalse(otherMix.tracks[1].muted)
        XCTAssertNil(otherMix.tracks[1].regionLayout)
        XCTAssertTrue(solo.monitoring(song, selection: []).tracks.allSatisfy(\.muted))
        solo.toggle(lock: false, selection: [second])
        XCTAssertEqual(solo.mode, .off)
        XCTAssertEqual(solo.monitoring(song, selection: [implicit]), original)
        XCTAssertEqual(song, original)
    }

    func testRegionSoloLockHonorsMutesAndIgnoresStaleKeys() {
        var song = MIDIComposition(notes: [MIDINote(pitch: 60, startTick: 0), MIDINote(pitch: 63, startTick: 0)])
        song.notes[0].isMuted = true
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 72, startTick: 0)], muted: true))
        let keys = Set(song.tracks.map { RegionKey(track: $0.id, region: $0.id) })
        var solo = MIDIRegionSolo()
        solo.toggle(lock: false, selection: [])
        solo.toggle(lock: true, selection: keys)
        XCTAssertEqual(solo.mode, .locked)
        let mix = solo.monitoring(song, selection: [])
        XCTAssertEqual(mix.current.playbackNotes.map(\.pitch), [63])
        XCTAssertTrue(mix.tracks[1].muted)
        song.setRegionsMuted(keys, muted: true)
        XCTAssertTrue(solo.monitoring(song, selection: []).audibleTracks.isEmpty)
        song.tracks[0].removeRegion(song.tracks[0].id)
        song.tracks.removeLast()
        XCTAssertTrue(solo.targets(in: song, selection: keys).isEmpty)
        XCTAssertTrue(solo.monitoring(song, selection: keys).tracks.allSatisfy(\.muted))
        solo.toggle(lock: false, selection: [])
        XCTAssertEqual(solo, MIDIRegionSolo())
        solo.toggle(lock: true, selection: [])
        XCTAssertTrue(solo.monitoring(song, selection: keys).tracks.allSatisfy(\.muted))
        solo.reset()
        XCTAssertEqual(solo.monitoring(song, selection: keys), song)
    }
}

extension MIDITimeTransformTests {
    func testThreeFourRegionGeometryLoopsAndExcerpt() throws {
        let meter = MIDIMeter(3, 4)
        let note = MIDINote(pitch: 60, startTick: 120, durationTicks: 240)
        var song = MIDIComposition(bars: 3, notes: [note], meter: meter)
        let id = song.current.id
        let key = RegionKey(track: id, region: id)
        XCTAssertEqual(song.current.regions.first?.ticks, 0..<1440)
        song.setRegionsMuted([key], muted: true)
        song.setRegionsMuted([key], muted: false)
        XCTAssertNil(song.current.regionLayout)
        song.toggleLoops([key])
        XCTAssertEqual(song.current.regions.first?.loopPeriod, 1440)
        XCTAssertEqual(song.current.playbackNotes.map(\.startTick), [120, 1560, 3000])
        let block = try XCTUnwrap(song.current.regions.first)
        XCTAssertEqual(block.range(in: meter), 0..<3)
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: [key]))
        XCTAssertFalse(group.canPlace(in: song, delta: 1, rows: 0, copy: false))
        let excerpt = try XCTUnwrap(group.excerpt(in: song))
        XCTAssertEqual(excerpt.meter, meter)
        XCTAssertEqual(excerpt.endTick, 4320)
        XCTAssertEqual(excerpt.notes.map(\.startTick), [120, 1560, 3000])
        song.toggleLoops([key])
        XCTAssertNotNil(song.current.placeRegion(id, at: 2, copy: true, limit: 3))
        XCTAssertEqual(song.current.regions.last?.ticks, 2880..<4320)
        XCTAssertEqual(song.current.regions.last?.range(in: meter), 2..<3)
    }

    func testThreeFourProjectEdgesForStretchTrimAndPaste() throws {
        let meter = MIDIMeter(3, 4)
        let note = MIDINote(pitch: 60, startTick: 960, durationTicks: 240)
        var song = MIDIComposition(bars: 1, notes: [note], meter: meter)
        let exact = try MIDITimeTransform(percent: 200).preview(song, ids: [note.id]).get()
        XCTAssertEqual(exact.notes.first?.durationTicks, 480)
        XCTAssertEqual(MIDITimeTransform(percent: 201).preview(song, ids: [note.id]),
                       .failure(.boundary(song.current.title)))
        song.resizeNotes([note.id: note], anchor: note.id, edge: .end, mode: .relative, ticks: 900)
        XCTAssertEqual(song.notes.first?.durationTicks, 480)
        let phrase = try XCTUnwrap(MIDIPhrase(song.current, ids: [note.id], time: nil))
        let pasted = try XCTUnwrap(song.paste(phrase, at: 1440))
        XCTAssertEqual(song.bars, 2)
        let group = try XCTUnwrap(RollNotes(song, ids: pasted.union([note.id])))
        let excerpt = try XCTUnwrap(group.excerpt(in: song))
        XCTAssertEqual(excerpt.meter, meter)
        XCTAssertEqual(excerpt.notes.map(\.startTick), [0, 480])
        XCTAssertNil(group.paste(into: &song, at: 1024 * 1440 - group.ticks.count + 1))
        XCTAssertNotNil(group.paste(into: &song, at: 1024 * 1440 - group.ticks.count))
        XCTAssertEqual(song.bars, 1024)
    }

    func testLastRegionInLongestMeterRoundTripsWithinSafetyLimit() throws {
        let meter = MIDIMeter(16, 2)
        let region = MIDIRegion(start: 1023, bars: 1, meter: meter)
        XCTAssertEqual(region.endTick, 1024 * MIDIMeter.maxBarTicks)
        XCTAssertEqual(region.range(in: meter), 1023..<1024)
        let data = try JSONEncoder().encode(region)
        XCTAssertEqual(try JSONDecoder().decode(MIDIRegion.self, from: data), region)
        var invalid = region
        invalid.durationTicks += 1
        let overflow = try JSONEncoder().encode(invalid)
        XCTAssertThrowsError(try JSONDecoder().decode(MIDIRegion.self, from: overflow))
    }

    func testDottedWholeStepAcrossShortBarsAndFlashbackLimit() {
        var song = MIDIComposition(bars: 1, meter: MIDIMeter(3, 4))
        XCTAssertNotNil(song.insertStep([60: 96], at: 0, length: 2880))
        XCTAssertEqual(song.bars, 3)
        XCTAssertNotNil(song.tieStep(at: 2880, length: 1440))
        XCTAssertEqual(song.bars, 4)
        XCTAssertEqual(song.notes.first?.durationTicks, 4320)
        let last = 1024 * 1440
        XCTAssertNil(song.insertFlashback([[MIDINote(pitch: 67, startTick: last - 120, durationTicks: 121)]]))
        XCTAssertNotNil(song.insertFlashback([[MIDINote(pitch: 67, startTick: last - 120, durationTicks: 120)]]))
        XCTAssertEqual(song.bars, 1024)
    }
}

extension MIDITimeTransformTests {
    @MainActor
    func testMeterChangeFreezesImplicitRegionsAndUndoRestoresTheirOriginalForm() throws {
        var original = MIDIComposition(bpm: 120, bars: 4, notes: [MIDINote(pitch: 62, startTick: 240)])
        original.current.regionBars = 4
        original.tracks.append(MIDITrack())
        let workspace = MIDIWorkspace(original)
        let history = UndoManager()
        history.groupsByEvent = false
        workspace.undoManager = history
        let meter = MIDIMeter(7, 8)
        history.beginUndoGrouping()
        XCTAssertTrue(workspace.composition.changeMeter(meter))
        history.endUndoGrouping()

        let changed = workspace.composition
        XCTAssertEqual(changed.tracks.map(\.meter), [meter, meter])
        XCTAssertEqual(changed.current.regionLayout, original.current.regions)
        XCTAssertNil(changed.current.regionBars)
        XCTAssertTrue(changed.tracks[1].isPlaceholder)
        XCTAssertEqual(changed.tracks[1].regions.first?.durationTicks, 1680)
        XCTAssertEqual(changed.notes, original.notes)
        XCTAssertEqual(changed.bars, 5)
        XCTAssertEqual(changed.duration, 8.75, accuracy: 0.000001)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(changed).data()).composition, changed)

        history.undo()
        XCTAssertEqual(workspace.composition, original)
        XCTAssertNil(workspace.composition.current.regionLayout)
        history.redo()
        XCTAssertEqual(workspace.composition, changed)
    }

    func testMeterChangeAndAppendRejectOverflowAtomically() {
        let end = 1024 * MIDIMeter.common.barTicks
        let source = MIDIComposition(bars: 1024, notes: [MIDINote(pitch: 62, startTick: end - 60, durationTicks: 60)])
        var edited = source
        XCTAssertFalse(edited.changeMeter(MIDIMeter(3, 4)))
        XCTAssertEqual(edited, source)

        let original = MIDIComposition(bars: 2, meter: MIDIMeter(3, 4))
        var destination = original
        XCTAssertThrowsError(try destination.appendMIDI(source)) { error in
            guard case MIDIComposition.ImportError.tooLong = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(destination, original)
    }

    func testAppendingLongBarsToShortBarsPreservesLateMIDIAndDestinationClock() throws {
        let host = MIDIMeter(3, 8)
        var song = MIDIComposition(bpm: 96, bars: 1, notes: [MIDINote(pitch: 53, startTick: 0)], meter: host)
        song.setKey(MIDIKeySignature(fifths: 2, minor: true), at: 0)
        let original = song
        var source = MIDIComposition(bpm: 144, bars: 2,
                                     notes: [MIDINote(pitch: 74, startTick: 6600, durationTicks: 120)],
                                     meter: MIDIMeter(7, 4))
        source.current.controls = [.init(tick: 6719, kind: .modulation, value: 72)]
        let imported = try MIDIComposition.readMIDI(source.midiData())
        try song.appendMIDI(imported)
        XCTAssertEqual(song.bpm, original.bpm)
        XCTAssertEqual(song.keyChanges, original.keyChanges)
        XCTAssertEqual(song.current, original.current)
        XCTAssertEqual(song.tracks.map(\.meter), [host, host])
        XCTAssertEqual(song.bars, 10)
        XCTAssertEqual(song.duration, 9.375, accuracy: 0.000001)
        XCTAssertEqual(song.tracks.last?.notes, imported.notes)
        XCTAssertEqual(song.tracks.last?.controls, source.current.controls)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)

        let reloaded = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(reloaded.meter, host)
        let added = try XCTUnwrap(reloaded.tracks.first { $0.notes.first?.pitch == 74 })
        XCTAssertEqual(added.notes.first?.startTick, 6600)
        XCTAssertEqual(added.notes.first?.durationTicks, 120)
        XCTAssertEqual(added.controls, source.current.controls)
    }

    func testLateExcerptRebasesChasedEventsAndClipsBothEdgesAcrossMeterChange() throws {
        var song = MIDIComposition(bpm: 120, bars: 5, notes: [
            MIDINote(pitch: 60, startTick: 7020, durationTicks: 240),
            MIDINote(pitch: 67, startTick: 9300, durationTicks: 240),
            MIDINote(pitch: 72, startTick: 9420, durationTicks: 120)
        ])
        let initial = MIDIKeySignature(fifths: -2, minor: false)
        let late = MIDIKeySignature(fifths: 1, minor: true)
        song.setKey(initial, at: 6720)
        song.setKey(late, at: 9419)
        song.current.controls = [.init(tick: 6900, kind: .bend, value: 2048),
                                 .init(tick: 9419, kind: .modulation, value: 40),
                                 .init(tick: 9420, kind: .bend, value: 0)]
        XCTAssertTrue(song.changeMeter(MIDIMeter(5, 4)))
        let range = 7140..<9420
        let clip = try XCTUnwrap(song.excerpt(in: range))
        XCTAssertEqual(clip.bars, 1)
        XCTAssertEqual(clip.meter, song.meter)
        let data = clip.midiData(endTick: range.count)
        let imported = try MIDIComposition.readMIDI(data)
        XCTAssertEqual(imported.meter, song.meter)
        XCTAssertEqual(imported.keyChanges, [KeyChange(tick: 0, key: initial), KeyChange(tick: 2279, key: late)])
        XCTAssertEqual(imported.notes.map(\.startTick), [0, 2160])
        XCTAssertEqual(imported.notes.map(\.durationTicks), [120, 120])
        XCTAssertEqual(imported.current.controls, [.init(tick: 0, kind: .bend, value: 2048),
                                                   .init(tick: 2279, kind: .modulation, value: 40)])
    }
}

extension MIDITimeTransformTests {
    func testOddMeterArrangementAndRulerSharePartialDivisions() {
        let meter = MIDIMeter(7, 8)
        let view = ArrangementViewport(bars: 2, width: 3360, meter: meter)
        var part = MIDITrack()
        part.meter = meter
        part.regionLayout = [MIDIRegion(start: 0, bars: 1, meter: meter),
                             MIDIRegion(start: 1, bars: 1, meter: meter)]
        for step in [320, 480] {
            let start = step == 320 ? 1600 : 1440
            let boundary = 1680.0 / Double(step)
            XCTAssertEqual(meter.cell(at: 1679, step: step), start..<1680)
            XCTAssertEqual(meter.cell(at: 1680, step: step), 1680..<(1680 + step))
            XCTAssertEqual(view.snappedTick(at: 1680, step: step), 1680)
            XCTAssertEqual(view.selection(from: 1679, to: 1681, step: step), start..<(1680 + step))
            XCTAssertEqual(view.selection(from: 3360, to: 3359, step: step), (start + 1680)..<3360)
            XCTAssertEqual(part.snappedSelection(from: boundary, to: Double(start) / Double(step), step: step)?.ticks,
                           start..<1680)
            XCTAssertEqual(part.snappedSelection(from: boundary, to: boundary + 1, step: step)?.ticks,
                           1680..<(1680 + step))
            XCTAssertEqual(part.snappedSelection(from: boundary, to: boundary - 0.01, step: step)?.ticks,
                           start..<1680)
            XCTAssertEqual(part.snappedSelection(from: 1660 / Double(step), to: 1679 / Double(step), step: step)?.ticks,
                           start..<1680)
        }
        XCTAssertEqual(MIDIMeter(1, 16).cell(at: 130, step: 480), 120..<240)
    }

    func testBrushInSevenEighthsVisitsEveryCellOnceInEitherDirection() throws {
        for step in [320, 480] {
            let starts = step == 320 ? [0, 320, 640, 960, 1280, 1600] : [0, 480, 960, 1440]
            let positions = starts + starts.map { $0 + 1680 }
            let edges = positions + [3360]
            let lengths = positions.indices.map { edges[$0 + 1] - edges[$0] }
            for reverse in [false, true] {
                var song = MIDIComposition(bars: 2, meter: MIDIMeter(7, 8))
                let from = reverse ? 3359 : 0
                var brush = try XCTUnwrap(MIDIBrush(song, scope: .track, tick: from, pitch: 60,
                                                    timing: .init(step: step), scale: nil, pattern: nil))
                brush.paint(&song, tick: reverse ? 0 : 3359, pitch: 60, shift: false)
                XCTAssertTrue(brush.paint(&song, tick: from, pitch: 60, shift: false).isEmpty)
                let notes = song.notes.sorted { $0.startTick < $1.startTick }
                XCTAssertEqual(notes.map(\.startTick), positions)
                XCTAssertEqual(notes.map(\.durationTicks), lengths)
            }
        }
    }

    func testShortDivisionPreservesBrushPatternPhaseAndSwingDownbeat() throws {
        let meter = MIDIMeter(7, 8)
        let pattern = try XCTUnwrap(MIDIBrushPattern([
            MIDINote(pitch: 60, startTick: 1600, durationTicks: 80),
            MIDINote(pitch: 64, startTick: 1680, durationTicks: 160)
        ], step: 320, meter: meter))
        XCTAssertEqual(pattern.count, 2)
        var song = MIDIComposition(bars: 2, meter: meter)
        var brush = try XCTUnwrap(MIDIBrush(song, scope: .track, tick: 1600, pitch: 60,
                                            timing: .init(step: 320), scale: nil, pattern: pattern))
        brush.paint(&song, tick: 2320, pitch: 60, shift: false)
        XCTAssertEqual(song.notes.map(\.pitch), [60, 64, 60, 64])
        XCTAssertEqual(song.notes.map(\.startTick), [1600, 1680, 2000, 2320])
        XCTAssertEqual(song.notes.map(\.durationTicks), [80, 160, 320, 160])

        var swing = try XCTUnwrap(MIDIBrush(song, scope: .track, tick: 1280, pitch: 72,
                                            timing: .init(step: 320, swing: 65), scale: nil, pattern: nil))
        let added = swing.paint(&song, tick: 2000, pitch: 72, shift: false)
        XCTAssertEqual(added.map(\.startTick), [1280, 1600, 1680, 2096])
        XCTAssertEqual(added.map(\.durationTicks), [320, 80, 416, 224])
    }
}

extension MIDITimeTransformTests {
    @MainActor
    func testAddingAnAttackToAnExistingLoopCannotPublishAnOversizedArrangement() {
        var song = MIDIComposition(bars: 1024, meter: MIDIMeter(16, 2))
        let block = MIDIRegion(startTick: 0, durationTicks: 48)
        song.current.regionLayout = [block]
        song.notes = [MIDINote(pitch: 60, startTick: 0, durationTicks: 24)]
        XCTAssertTrue(song.current.setLoop(block.id, until: song.endTick, limit: song.bars))
        let workspace = MIDIWorkspace(song)
        let history = UndoManager()
        workspace.undoManager = history
        workspace.composition.notes.append(MIDINote(pitch: 67, startTick: 12, durationTicks: 24))
        XCTAssertEqual(workspace.rejectedLoopEdits, 1)
        XCTAssertEqual(workspace.composition, song)
        XCTAssertFalse(history.canUndo)
    }
}

extension MIDITimeTransformTests {
    func testTempoCurveFollowsDestinationThroughEditingCopyAndMove() throws {
        let curve = MIDITempoCurve(bend: -0.75, division: 32)
        var song = MIDIComposition(bars: 2)
        song.tempoEvents = [.init(tick: 0, microseconds: 500123), .init(tick: 480, microseconds: 600123)]
        XCTAssertTrue(song.setTempoCurve(curve, at: 480))
        XCTAssertTrue(song.moveTempo(from: 480, to: 720, bpm: 100))
        XCTAssertTrue(song.copyTempoPoint(from: 720, to: 1440))
        XCTAssertEqual(song.tempoEvents.map(\.microseconds), [500123, 600123, 600123])
        XCTAssertEqual(song.tempoEvents.map(\.curve), [nil, curve, curve])
        XCTAssertTrue(song.setTempo(90, at: 720))
        XCTAssertEqual(song.tempoEvents[1].curve, curve)
        XCTAssertEqual(song.tempoEvents[1].microseconds, 666667)
        XCTAssertTrue(song.setTempoCurve(nil, at: 1440))
        XCTAssertEqual(song.tempoEvents.map(\.curve), [nil, curve, nil])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        let valid = song
        XCTAssertFalse(song.setTempoCurve(curve, at: 0))
        XCTAssertFalse(song.setTempoCurve(curve, at: 123))
        XCTAssertFalse(song.setTempoCurve(.init(bend: 1.01), at: 720))
        XCTAssertFalse(song.setTempoCurve(.init(bend: .nan), at: 720))
        XCTAssertFalse(song.setTempoCurve(.init(division: 3), at: 720))
        XCTAssertEqual(song, valid)
    }

    func testInsertingTempoInsideCurveSplitsNormalizedShape() throws {
        for bend in [-1.0, -0.5, 0, 0.5, 1] {
            var song = MIDIComposition(bpm: 80, bars: 2)
            let curve = MIDITempoCurve(bend: bend, division: 32)
            XCTAssertTrue(song.setTempo(80, at: 480))
            XCTAssertTrue(song.setTempo(208, at: 2400))
            XCTAssertTrue(song.setTempoCurve(curve, at: 2400))
            let split = curve.fraction(0.25)
            XCTAssertTrue(song.setTempo(80 + Int(128 * split), at: 960))
            XCTAssertEqual(song.tempoEvents.map(\.tick), [480, 960, 2400])
            XCTAssertNil(song.tempoEvents[0].curve)
            let left = try XCTUnwrap(song.tempoEvents[1].curve)
            let right = try XCTUnwrap(song.tempoEvents[2].curve)
            XCTAssertEqual([left.division, right.division], [32, 32])
            for u in [0.0, 0.25, 0.5, 0.75, 1] {
                XCTAssertEqual(split * left.fraction(u), curve.fraction(0.25 * u), accuracy: 1e-12)
                XCTAssertEqual(split + (1 - split) * right.fraction(u),
                               curve.fraction(0.25 + 0.75 * u), accuracy: 1e-12)
            }
        }
    }

    func testTempoCurveExtendsBarsForAudioOrRejectsAtomically() {
        for bars in [1, 1024] {
            var song = MIDIComposition(bpm: 120, bars: bars)
            let start = song.endTick - 1920
            if start > 0 { XCTAssertTrue(song.setTempo(120, at: start)) }
            XCTAssertTrue(song.setTempo(240, at: start + 1440))
            let region = AudioRegion(startTick: start, firstFrame: 0, endFrame: 83000)
            song.stems = [AudioStem(name: "Guide", bookmark: Data([1]), scoped: false, rate: 48000,
                                    frames: 83000, peaks: Data([0]), regions: [region])]
            let original = song
            let result = song.setTempoCurve(.init(), at: start + 1440)
            if bars == 1 {
                XCTAssertTrue(result)
                XCTAssertEqual(song.bars, 2)
                XCTAssertEqual(song.stems, original.stems)
            } else {
                XCTAssertFalse(result)
                XCTAssertEqual(song, original)
            }
        }
    }

    func testInsertAtPlayheadChasesExactTempoAndOnlySplitsActiveCurve() {
        var song = MIDIComposition(bpm: 120, bars: 1)
        let curve = MIDITempoCurve(bend: 0.5, division: 64)
        song.tempoEvents = [.init(tick: 960, bpm: 180, curve: curve),
                            .init(tick: 1200, microseconds: 600123)]
        let effective = song.tempoMap.microseconds(at: 480)
        XCTAssertTrue(song.insertTempoPoint(at: 480))
        XCTAssertEqual(song.tempoEvents[0].microseconds, effective)
        XCTAssertNotNil(song.tempoEvents[0].curve)
        XCTAssertNotNil(song.tempoEvents[1].curve)
        XCTAssertTrue(song.insertTempoPoint(at: 1410))
        XCTAssertEqual(song.tempoEvents.last, MIDITempoPoint(tick: 1410, microseconds: 600123))
        let original = song
        XCTAssertFalse(song.insertTempoPoint(at: 0))
        XCTAssertFalse(song.insertTempoPoint(at: 480))
        XCTAssertFalse(song.insertTempoPoint(at: 1920))
        XCTAssertEqual(song, original)
    }

    func testTempoPointsSetReplaceDeleteAndRejectInvalidEditsAtomically() {
        var song = MIDIComposition(bpm: 120, bars: 2, meter: MIDIMeter(7, 8))
        XCTAssertTrue(song.setTempo(90, at: 1680))
        XCTAssertTrue(song.setTempo(140, at: 480))
        XCTAssertTrue(song.setTempo(132, at: 480))
        XCTAssertTrue(song.setTempo(100, at: 0))
        XCTAssertEqual(song.bpm, 100)
        XCTAssertEqual(song.tempoEvents.map(\.tick), [480, 1680])
        XCTAssertEqual(song.tempoMap.bpm(at: 479), 100)
        XCTAssertEqual(song.tempoMap.bpm(at: 480), 132)
        XCTAssertEqual(song.tempoMap.bpm(at: 1680), 90)
        let valid = song
        XCTAssertFalse(song.setTempo(nil, at: 0))
        XCTAssertFalse(song.setTempo(nil, at: 42))
        XCTAssertFalse(song.setTempo(3, at: 0))
        XCTAssertFalse(song.setTempo(1000, at: 480))
        XCTAssertFalse(song.setTempo(124, at: -1))
        XCTAssertFalse(song.setTempo(124, at: 3360))
        XCTAssertFalse(song.moveTempo(from: 480, to: 1680, bpm: 98))
        XCTAssertFalse(song.moveTempo(from: 0, to: 120, bpm: 110))
        XCTAssertFalse(song.moveTempo(from: 480, to: 0, bpm: 110))
        XCTAssertFalse(song.moveTempo(from: 42, to: 120, bpm: 110))
        XCTAssertEqual(song, valid)
        XCTAssertTrue(song.setTempo(nil, at: 480))
        XCTAssertEqual(song.tempoMap.bpm(at: 1679), 100)
        XCTAssertTrue(song.setTempo(999, at: 3359))
        XCTAssertEqual(song.tempoMap.bpm(at: 3359), 999)
    }

    func testTempoDragPreservesExactImportedValuesAndOrdering() {
        var song = MIDIComposition(bpm: 120, bars: 2)
        let opening = MIDITempoPoint(tick: 0, microseconds: 500123)
        let imported = MIDITempoPoint(tick: 480, microseconds: 600123)
        song.tempoEvents = [opening, imported, MIDITempoPoint(tick: 960, bpm: 90)]
        XCTAssertTrue(song.moveTempo(from: 480, to: 1440, bpm: imported.bpm))
        XCTAssertEqual(song.tempoEvents.map(\.tick), [0, 960, 1440])
        XCTAssertEqual(song.tempoEvents.last?.microseconds, imported.microseconds)
        XCTAssertEqual(song.tempoEvents.first, opening)
        XCTAssertTrue(song.setTempo(150, at: 1440))
        XCTAssertEqual(song.tempoEvents.last?.microseconds, 400000)
        XCTAssertTrue(song.setTempo(125, at: 0))
        XCTAssertEqual(song.tempoEvents.map(\.tick), [960, 1440])
        XCTAssertEqual(song.tempoMap.microseconds(at: 0), 480000)
    }

    func testTempoEditFitsAudioOrRejectsTheWholeEdit() {
        var song = MIDIComposition(bpm: 120, bars: 1)
        let region = AudioRegion(startTick: 0, firstFrame: 0, endFrame: 96000)
        song.stems = [AudioStem(name: "Guide", bookmark: Data([1]), scoped: false, rate: 48000,
                                frames: 96000, peaks: Data([0]), regions: [region])]
        XCTAssertTrue(song.setTempo(240, at: 960))
        XCTAssertEqual(song.bars, 2)
        XCTAssertEqual(song.stems.first?.regions, [region])

        var late = MIDIComposition(bpm: 120, bars: 1024)
        late.stems = song.stems
        let start = late.endTick - 1920
        late.stems[0].regions[0].startTick = start
        let original = late
        XCTAssertFalse(late.setTempo(240, at: start + 960))
        XCTAssertEqual(late, original)
        XCTAssertFalse(late.setTempo(240, at: 0))
        XCTAssertEqual(late, original)
    }

    @MainActor
    func testTempoPointDragIsOneUndoStep() {
        var song = MIDIComposition(bpm: 120, bars: 2)
        XCTAssertTrue(song.setTempo(96, at: 480))
        let workspace = MIDIWorkspace(song)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        workspace.editing(true)
        XCTAssertTrue(workspace.composition.moveTempo(from: 480, to: 960, bpm: 104))
        XCTAssertTrue(workspace.composition.moveTempo(from: 960, to: 1440, bpm: 108))
        workspace.editing(false)
        manager.endUndoGrouping()
        let result = workspace.composition
        manager.undo()
        XCTAssertEqual(workspace.composition, song)
        XCTAssertFalse(manager.canUndo)
        manager.redo()
        XCTAssertEqual(workspace.composition, result)
    }
}

extension MIDITimeTransformTests {
    func testCopyTempoPointPreservesSourceAndExactTimingAtEitherOrigin() {
        var song = MIDIComposition(bpm: 120, bars: 2)
        XCTAssertTrue(song.copyTempoPoint(from: 0, to: 960))
        XCTAssertEqual(song.tempoEvents, [MIDITempoPoint(tick: 960, bpm: 120)])
        let first = MIDITempoPoint(tick: 0, microseconds: 500123)
        let second = MIDITempoPoint(tick: 960, microseconds: 600123)
        song.tempoEvents = [first, second]
        XCTAssertTrue(song.copyTempoPoint(from: 0, to: 1920))
        XCTAssertTrue(song.copyTempoPoint(from: 960, to: 480))
        XCTAssertEqual(song.tempoEvents.map(\.tick), [0, 480, 960, 1920])
        XCTAssertEqual(song.tempoEvents.map(\.microseconds), [500123, 600123, 600123, 500123])
        let valid = song
        for (source, target) in [(480, 0), (960, 480), (960, 960), (1, 120), (0, -1), (0, 3840)] {
            XCTAssertFalse(song.copyTempoPoint(from: source, to: target))
            XCTAssertEqual(song, valid)
        }
    }

    func testTempoPointCopyRefusesToPushAudioPastProjectLimit() {
        var song = MIDIComposition(bpm: 120, bars: 1024)
        let start = song.endTick - 1920
        song.tempoEvents = [MIDITempoPoint(tick: 480, bpm: 240), MIDITempoPoint(tick: 960, bpm: 120)]
        let region = AudioRegion(startTick: start, firstFrame: 0, endFrame: 96000)
        song.stems = [AudioStem(name: "Guide", bookmark: Data([1]), scoped: false, rate: 48000,
                                frames: 96000, peaks: Data([0]), regions: [region])]
        let original = song
        XCTAssertFalse(song.copyTempoPoint(from: 480, to: start))
        XCTAssertEqual(song, original)
    }
}

extension MIDITimeTransformTests {
    private var changingMeter: MIDIMeter {
        MIDIMeter(4, 4, changes: [
            MIDIMeterChange(tick: 2370, meter: MIDIMeter(7, 8)),
            MIDIMeterChange(tick: 4050, meter: MIDIMeter(3, 4))
        ])
    }

    func testSignatureChangeClosesShortBeatAndRestartsRollGrid() {
        let meter = changingMeter
        let song = MIDIComposition(bars: 4, meter: meter)
        let grid = MIDIRollGrid(song: song, beatWidth: 48)
        let boundaries = [0, 480, 960, 1440, 1920, 2370, 2610, 2850, 3090, 3330, 3570, 3810, 4050, 4530, 5010, 5490]
        XCTAssertEqual(grid.beatCount, 15)
        XCTAssertEqual(grid.width, 549, accuracy: 1e-8)
        XCTAssertEqual(grid.visibleBeats(scrollX: 230, width: 55), 4..<8)
        XCTAssertEqual(grid.visibleBeats(scrollX: 548, width: 20), 14..<16)
        XCTAssertEqual(grid.barWidth(at: 4), 45, accuracy: 1e-8)
        XCTAssertEqual(grid.barWidth(at: 5), 168, accuracy: 1e-8)
        XCTAssertEqual(meter.beat(at: -1), -1)
        XCTAssertEqual(meter.beat(at: -481), -2)
        XCTAssertEqual(meter.tick(atBeat: -2), -960)
        for (index, tick) in boundaries.enumerated() {
            XCTAssertEqual(meter.tick(atBeat: index), tick)
            XCTAssertEqual(meter.beat(at: tick), index)
            XCTAssertEqual(meter.beat(at: tick - 1), index - 1)
            XCTAssertEqual(grid.bar(at: index), meter.bar(at: tick))
            XCTAssertEqual(grid.isBar(index), [0, 4, 5, 12, 15].contains(index))
            XCTAssertEqual(grid.x(at: index), Double(tick) / 10, accuracy: 1e-8)
        }
    }

    func testChangingMeterViewportKeepsLinearTicksThroughScrollZoomAndFit() {
        let view = ArrangementViewport(bars: 4, width: 549, meter: changingMeter)
        XCTAssertEqual(view.visible, 0..<4)
        for (bar, tick) in [0, 1920, 2370, 4050, 5490].enumerated() {
            XCTAssertEqual(view.x(Double(bar)), Double(tick) / 10, accuracy: 1e-8)
            XCTAssertEqual(view.tick(at: view.xForTick(tick)), Double(tick), accuracy: 1e-7)
        }
        XCTAssertEqual(view.bar(at: 236.9), 1)
        XCTAssertEqual(view.bar(at: 237), 2)
        XCTAssertEqual(view.tickWidth(240), 24, accuracy: 1e-8)
        let focused = view.zoomed(to: 0.85, at: 237)
        XCTAssertEqual(focused.tick(at: 237), 2370, accuracy: 1e-7)
        let fit = view.fitting(2370..<4050)
        XCTAssertEqual(fit.visible, 2..<3)
        XCTAssertEqual(fit.x(2), 0, accuracy: 1e-7)
        XCTAssertEqual(fit.x(3), 549, accuracy: 1e-7)
        let end = fit.following(tick: 5489)
        XCTAssertEqual(end.tick(at: end.width), 5490, accuracy: 1e-7)
        XCTAssertEqual(end.bar(at: end.width), 3)
        XCTAssertEqual(end.beatTick(at: end.width), 5010)
    }

    func testTrimMinimumPreservesTheFixedEdgeAcrossPartialCells() {
        let view = ArrangementViewport(bars: 4, width: 549, meter: changingMeter)
        func minimum(_ range: Range<Int>, leading: Bool, snap: ArrangementSnap) -> Int {
            let fixed = leading ? range.upperBound - 1 : range.lowerBound
            let step = view.step(at: fixed, snap: snap, division: 320)
            return view.meter.trimMinimum(in: range, leading: leading, step: step)
        }
        XCTAssertEqual(minimum(0..<2370, leading: true, snap: .bar), 450)
        XCTAssertEqual(minimum(0..<2370, leading: true, snap: .beat), 450)
        XCTAssertEqual(minimum(2370..<4050, leading: true, snap: .beat), 240)
        XCTAssertEqual(minimum(2370..<4050, leading: true, snap: .division), 80)
        XCTAssertEqual(minimum(2370..<4000, leading: true, snap: .division), 30)
        XCTAssertEqual(minimum(4000..<5100, leading: false, snap: .division), 50)
        XCTAssertEqual(minimum(4050..<5100, leading: false, snap: .beat), 480)
        XCTAssertEqual(minimum(2400..<4500, leading: false, snap: .beat), 210)
        for leading in [true, false] {
            XCTAssertEqual(minimum(2399..<2407, leading: leading, snap: .bar), 8)
            XCTAssertEqual(minimum(2399..<2407, leading: leading, snap: .tick), 1)
            XCTAssertEqual(view.meter.trimMinimum(in: 0..<0, leading: leading, step: 480), 0)
        }
    }

    func testChangingMeterSnapUsesGridAtEachEndpointAndDragDestination() {
        let view = ArrangementViewport(bars: 4, width: 549, meter: changingMeter)
        XCTAssertEqual(changingMeter.cell(at: 2369, step: 480), 1920..<2370)
        XCTAssertEqual(changingMeter.cell(at: 4049, step: 320), 3970..<4050)
        XCTAssertEqual(view.step(at: 1950, snap: .bar, division: 320), 450)
        XCTAssertEqual(view.step(at: 2370, snap: .beat, division: 320), 240)
        XCTAssertEqual(view.snappedTick(at: 270, snap: .bar, division: 320), 2370)
        XCTAssertEqual(view.snappedTick(at: 270, snap: .beat, division: 320), 2610)
        XCTAssertEqual(view.snappedTick(at: 270, snap: .division, division: 320), 2690)
        XCTAssertEqual(view.selection(from: 270, to: 232, snap: .beat, division: 320), 1920..<2850)
        XCTAssertEqual(view.selection(from: 399, to: 408, snap: .division, division: 320), 3970..<4370)
        XCTAssertEqual(view.tickDelta(45, from: 1920, snap: .bar, division: 320), 450)
        XCTAssertEqual(view.tickDelta(-45, from: 2370, snap: .bar, division: 320), -450)
        XCTAssertEqual(view.tickDelta(8, from: 3970, snap: .division, division: 320), 80)
        let compact = ArrangementViewport(bars: 4, width: 285, meter: changingMeter)
        XCTAssertEqual(compact.step(at: 0, snap: .smart, division: 120), 480)
        XCTAssertEqual(compact.step(at: 2370, snap: .smart, division: 120), 1680)
    }
}

extension MIDITimeTransformTests {
    func testPencilAndLengthHandleRespectSelectedRegionAtShortBar() {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 3000, meter: MIDIMeter(7, 8))])
        let cell = meter.cell(at: 2940, step: 480)
        let region = MIDIRegion(startTick: 0, durationTicks: 3000)
        let note = MIDINote(pitch: 60, startTick: 2880, durationTicks: 120)
        var song = MIDIComposition(bars: 4, notes: [note], meter: meter)
        song.current.regionLayout = [region, MIDIRegion(startTick: 3000, durationTicks: 1680)]
        let scope = RollScope.regions([RegionKey(track: song.current.id, region: region.id)])
        XCTAssertEqual(scope.pencilSpan(in: region, cell: cell, end: song.endTick), 2880..<3000)
        XCTAssertEqual(RollScope.track.pencilSpan(in: region, cell: cell, end: song.endTick), 2880..<3360)
        var loop = region
        loop.loopPeriod = 2940
        XCTAssertEqual(RollScope.track.pencilSpan(in: loop, cell: cell, end: song.endTick), 2880..<2940)
        song.resizeNotes([note.id: note], anchor: note.id, edge: .end, mode: .relative,
                         ticks: 480, across: true, constrainToRegion: true)
        XCTAssertEqual(song.notes, [note])
    }
}
