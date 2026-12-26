import AVFoundation
import CoreMIDI
import XCTest
@testable import Resona

final class MIDIExpressionTests: XCTestCase {
    func testLastBendWinsUntilReleaseAndRepeatedKeysDoNotStealPriority() {
        var input = MIDIExpression()
        XCTAssertEqual(input.pitchBendValue, 8192)
        XCTAssertFalse(input.handle(keyCode: 0, down: true))
        XCTAssertTrue(input.handle(keyCode: 18, down: true))
        XCTAssertEqual(input.bend, -8192)
        XCTAssertEqual(input.pitchBendValue, 0)
        XCTAssertTrue(input.handle(keyCode: 19, down: true))
        input.handle(keyCode: 18, down: true)
        XCTAssertEqual(input.bend, 8191)
        XCTAssertEqual(input.pitchBendValue, 16383)
        input.handle(keyCode: 19, down: false)
        XCTAssertEqual(input.bend, -8192)
        input.handle(keyCode: 18, down: false)
        XCTAssertEqual(input, MIDIExpression())
    }

    func testPhysicalModulationKeysLatchIndependentlyOfPitch() {
        var input = MIDIExpression()
        input.handle(keyCode: 19, down: true)
        let codes: [UInt16] = [21, 23, 22, 26, 28, 20]
        for (keyCode, expected) in zip(codes, [25, 51, 76, 102, 127, 0]) {
            XCTAssertTrue(input.handle(keyCode: keyCode, down: true))
            XCTAssertTrue(input.handle(keyCode: keyCode, down: false))
            XCTAssertEqual(input.modulation, expected)
            XCTAssertEqual(input.bend, 8191)
        }
        XCTAssertFalse(input.handle(keyCode: 25, down: true))
        input.handle(keyCode: 19, down: false)
        XCTAssertEqual(input, MIDIExpression())
    }

    func testWheelAndPointerClampAndRestoreExternalBend() {
        var input = MIDIExpression(bend: 9000, modulation: -24)
        XCTAssertEqual(input.pitchBendValue, 16383)
        XCTAssertEqual(input.modulation, 0)
        input.modulation = 132
        input.bend = -10500
        XCTAssertEqual(input.pitchBendValue, 0)
        XCTAssertEqual(input.modulation, 127)
        input.bend = 480
        input.handle(keyCode: 19, down: true)
        input.dragBend(-0.5)
        XCTAssertEqual(input.pitchBendValue, 4096)
        input.dragBend(-2)
        XCTAssertEqual(input.pitchBendValue, 0)
        input.dragBend(nil)
        XCTAssertEqual(input.pitchBendValue, 16383)
        input.handle(keyCode: 19, down: false)
        XCTAssertEqual(input.bend, 480)
    }

    @MainActor
    func testLiveSamplerRetainsPendingControlsAndResetsOnSilenceAndTrackChange() throws {
        let piano = MIDILivePiano()
        defer { piano.close() }
        let expression = MIDIExpression(bend: 4096, modulation: 102)
        piano.setExpression(expression)
        let pianoTrack = MIDITrack()
        try piano.prepare(pianoTrack, mix: InstrumentMix(pianoTrack))
        XCTAssertEqual(piano.expression, expression)
        piano.silence()
        XCTAssertEqual(piano.expression, MIDIExpression())
        piano.setExpression(expression)
        let guitar = MIDITrack(program: 24)
        try piano.prepare(guitar, mix: InstrumentMix(guitar))
        XCTAssertEqual(piano.expression, MIDIExpression())
    }
}

extension MIDIExpressionTests {
    func testCoreMIDIExpressionPacketsDecodeSignedBendAndControlChanges() {
        var list = MIDIEventList()
        let words = [
            MIDI1UPPitchBend(1, 7, 0, 0),
            MIDI1UPPitchBend(1, 7, 0, 64),
            MIDI1UPPitchBend(1, 7, 37, 65),
            MIDI1UPPitchBend(1, 7, 127, 127),
            MIDI1UPControlChange(1, 7, 1, 98),
            MIDI1UPControlChange(1, 7, 64, 127),
            MIDI1UPControlChange(1, 7, 121, 0),
            MIDI1UPControlChange(1, 7, 1, 0),
            MIDI1UPControlChange(1, 7, 123, 0)
        ]
        let packet = MIDIEventListInit(&list, ._1_0)
        XCTAssertNotNil(MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, words.count, words))
        let messages = MIDIInputMessage.decode(&list)
        XCTAssertTrue(messages.allSatisfy { $0.group == 1 && $0.channel == 7 })
        XCTAssertEqual(messages.map(\.action), [
            .pitchBend(-8192), .pitchBend(0), .pitchBend(165), .pitchBend(8191),
            .modulation(98), .pedal(true), .resetControllers, .modulation(0), .reset
        ])
    }

    func testControllerResetReleasesOnlyItsPedalWithoutLiftingHeldNotes() {
        var held = MIDIHeldKeys()
        let a = MIDIHeldKeys.Origin(source: 1, channel: 1)
        let b = MIDIHeldKeys.Origin(source: 1, channel: 2)
        XCTAssertEqual(held.route(.note(64, 99), from: a), [.press(64, 99)])
        XCTAssertEqual(held.route(.pedal(true), from: a), [.pedal(true)])
        XCTAssertEqual(held.route(.pedal(true), from: b), [])
        XCTAssertEqual(held.route(.pitchBend(-3940), from: a), [])
        XCTAssertEqual(held.route(.modulation(89), from: b), [])
        XCTAssertEqual(held.route(.resetControllers, from: a), [])
        XCTAssertEqual(held.route(.resetControllers, from: b), [.pedal(false)])
        XCTAssertEqual(held.route(.note(64, 0), from: a), [.lift(64)])
    }
}

extension MIDIExpressionTests {
    private func file(_ tracks: [[UInt8]]) -> Data {
        var data = Data([77, 84, 104, 100, 0, 0, 0, 6, 0, tracks.count == 1 ? 0 : 1, 0, UInt8(tracks.count), 0, 96])
        for track in tracks {
            data.append(contentsOf: [77, 84, 114, 107, 0, 0, 0, UInt8(track.count + 4)])
            data.append(contentsOf: track)
            data.append(contentsOf: [0, 255, 47, 0])
        }
        return data
    }

    func testMIDIFileExpressionChannelSplitResolutionAndControllerReset() throws {
        let data = file([[
            0, 0xE6, 37, 65, 0, 0xB6, 1, 77, 0, 0x96, 60, 100,
            0, 0xBC, 1, 82, 0, 0x9C, 69, 85, 48, 0xE6, 127, 127,
            48, 0xB6, 121, 0, 0, 0x86, 60, 0, 0, 0x8C, 69, 0
        ]])
        let song = try MIDIComposition.readMIDI(data)
        XCTAssertEqual(song.tracks.compactMap(\.sourceChannel), [6, 12])
        let first = try XCTUnwrap(song.tracks.first)
        XCTAssertEqual(first.controls.filter { $0.kind == .bend }.map(\.value), [165, 8191, 0])
        XCTAssertEqual(first.controls.filter { $0.kind == .bend }.map(\.tick), [0, 240, 480])
        XCTAssertEqual(first.controls.filter { $0.kind == .modulation }.map(\.value), [77, 0])
        XCTAssertEqual(song.tracks.last?.controls, [MIDIControlPoint(tick: 0, kind: .modulation, value: 82)])
        let imported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(imported.tracks.map(\.sourceChannel), song.tracks.map(\.sourceChannel))
        XCTAssertEqual(imported.tracks.map(\.controls), song.tracks.map(\.controls))
    }

    func testMIDIFileExpressionDedicatedTrackAndDuplicatedChannelReservation() throws {
        let data = file([
            [0, 0xFF, 0x51, 3, 7, 161, 32],
            [0, 0xB7, 1, 91, 48, 0xE7, 0, 0],
            [0, 0x97, 72, 96, 96, 0x87, 72, 0]
        ])
        var song = try MIDIComposition.readMIDI(data)
        XCTAssertEqual(song.current.controls, [
            MIDIControlPoint(tick: 0, kind: .modulation, value: 91),
            MIDIControlPoint(tick: 240, kind: .bend, value: -8192)
        ])
        var copy = song.current
        copy.id = UUID()
        copy.controls = [MIDIControlPoint(tick: 30, kind: .modulation, value: 5)]
        song.tracks.append(copy)
        var reserved = MIDITrack(notes: [MIDINote(pitch: 62, startTick: 0)])
        reserved.sourceChannel = 0
        song.tracks.append(reserved)
        let imported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(imported.tracks.compactMap(\.sourceChannel), [7, 1, 0])
        XCTAssertEqual(imported.tracks.map(\.controls), song.tracks.map(\.controls))
    }

    func testMIDIFileExpressionOrderAndExcerptChase() throws {
        let a = MIDINote(pitch: 60, startTick: 0)
        let b = MIDINote(pitch: 60, startTick: 480, velocity: 101)
        var song = MIDIComposition(notes: [a, b])
        song.current.sourceChannel = 5
        song.current.controls = [
            MIDIControlPoint(tick: 60, kind: .modulation, value: 72),
            MIDIControlPoint(tick: 90, kind: .bend, value: -128),
            MIDIControlPoint(tick: 480, kind: .bend, value: 165),
            MIDIControlPoint(tick: 480, kind: .modulation, value: 127),
            MIDIControlPoint(tick: 960, kind: .modulation, value: 0)
        ]
        let excerpt = try XCTUnwrap(song.excerpt(in: 240..<720))
        XCTAssertEqual(excerpt.current.sourceChannel, 5)
        let chased = excerpt.current.controls.filter { $0.tick == 0 }
        XCTAssertTrue(chased.contains(MIDIControlPoint(tick: 0, kind: .modulation, value: 72)))
        XCTAssertTrue(chased.contains(MIDIControlPoint(tick: 0, kind: .bend, value: -128)))
        let bytes = excerpt.midiData(endTick: 480)
        XCTAssertNotNil(bytes.range(of: Data([0x85, 60, 0, 0, 0xE5, 37, 65, 0, 0xB5, 1, 127, 0, 0x95, 60, 101])))
        let imported = try MIDIComposition.readMIDI(bytes)
        XCTAssertEqual(imported.current.controls, excerpt.current.controls)
        XCTAssertEqual(imported.notes.map(\.durationTicks), [240, 240])
    }
}

extension MIDIExpressionTests {
    func testOrphanControllerChannelRetainsTitlePatchAndPositionInMixedFile() throws {
        let data = file([
            [0, 0xFF, 0x51, 3, 7, 161, 32],
            [0, 0xFF, 3, 5, 87, 104, 101, 101, 108, 0, 0xC5, 42, 24, 0xE5, 37, 65, 72, 0xB5, 1, 55],
            [0, 0xB3, 1, 44],
            [0, 0xC3, 25, 0, 0x93, 60, 80, 96, 0x83, 60, 0]
        ])
        let source = try MIDIComposition.readMIDI(data)
        for song in [source, try MIDIComposition.readMIDI(source.midiData())] {
            XCTAssertEqual(song.tracks.compactMap(\.sourceChannel), [5, 3])
            XCTAssertEqual(song.tracks.map(\.program), [42, 25])
            XCTAssertEqual(song.current.name, "Wheel")
            XCTAssertTrue(song.notes.isEmpty)
            XCTAssertEqual(song.current.controls, [
                MIDIControlPoint(tick: 120, kind: .bend, value: 165),
                MIDIControlPoint(tick: 480, kind: .modulation, value: 55)
            ])
            XCTAssertEqual(song.tracks.last?.controls, [MIDIControlPoint(tick: 0, kind: .modulation, value: 44)])
            XCTAssertEqual(song.tracks.last?.notes.first?.pitch, 60)
        }
    }

    func testControllerOnlySongRoundTripAndUnrelatedMessagesStayEmpty() throws {
        var song = MIDIComposition(bars: 3)
        song.current.program = 41
        song.current.sourceChannel = 14
        song.current.name = "Expression"
        song.current.controls = [
            .init(tick: 3900, kind: .modulation, value: 98),
            .init(tick: 5760, kind: .modulation, value: 0)
        ]
        song.tracks.append(MIDITrack())
        song.active = 1
        let imported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(imported.tracks.count, 1)
        XCTAssertEqual(imported.bars, 3)
        XCTAssertTrue(imported.notes.isEmpty)
        XCTAssertEqual(imported.current.controls, song.tracks[0].controls)
        XCTAssertEqual(imported.current.name, "Expression")
        XCTAssertEqual(imported.current.sourceChannel, 14)
        XCTAssertEqual(imported.current.program, 41)
        XCTAssertThrowsError(try MIDIComposition.readMIDI(file([[0, 0xC5, 21, 0, 0xB5, 70, 100]]))) { error in
            guard case MIDIComposition.ImportError.empty = error else { return XCTFail("Expected an empty file error") }
        }
    }
}

extension MIDIExpressionTests {
    private func changingTempo() -> MIDIComposition {
        var song = MIDIComposition(bpm: 120, bars: 2, notes: [
            MIDINote(pitch: 60, startTick: 240, durationTicks: 960),
            MIDINote(pitch: 67, startTick: 1680, durationTicks: 720)
        ])
        song.tempoEvents = [.init(tick: 960, bpm: 60), .init(tick: 1440, bpm: 240)]
        song.current.controls = [.init(tick: 1200, kind: .modulation, value: 40)]
        return song
    }

    func testVariableTempoCycleKeepsNotesControlsAndClickInPhase() throws {
        let song = changingTempo()
        let cycle = 480..<1920
        let (engine, sequence, _) = try MIDITransport.makeGraph(song, cycle: cycle)
        defer { engine.stop() }
        let track = sequence.tracks[0]
        let click = try MIDITransport.addClick(to: sequence, engine: engine, range: cycle, loop: true, countIn: 0, song: song)
        XCTAssertEqual(track.loopRange.length, 3.5, accuracy: 0.00001)
        XCTAssertEqual(click.loopRange.length, track.loopRange.length, accuracy: 0.00001)
        var starts = [Double](), lengths = [Double](), wheels = [Double](), clicks = [Double]()
        track.enumerateEvents(in: AVMakeBeatRange(0, 10)) { event, time, _ in
            if let note = event as? AVMIDINoteEvent {
                starts.append(time.pointee)
                lengths.append(note.duration)
            } else if event is AVMIDIControlChangeEvent { wheels.append(time.pointee) }
        }
        click.enumerateEvents(in: AVMakeBeatRange(0, 10)) { _, time, _ in clicks.append(time.pointee) }
        XCTAssertEqual(starts, [0, 3.25])
        XCTAssertEqual(lengths, [2, 0.25])
        XCTAssertEqual(wheels, [0, 0, 2, 2])
        XCTAssertEqual(clicks, [0, 1, 3])
        let window = PlaybackWindow(end: song.endTick, start: 480, cycle: cycle, leadInBeats: 0, song: song)
        XCTAssertEqual(window.performanceTick(atBeat: 3.5 * 10 + 2), 10 * cycle.count + 1200)
        var next = song.current
        next.controls[0].tick = 1440
        next.notes[1].startTick = 1560
        window.replace(song.current, with: next, on: track)
        var edited = [Double]()
        track.enumerateEvents(in: AVMakeBeatRange(0, 10)) { _, time, _ in edited.append(time.pointee) }
        XCTAssertEqual(edited, [0, 0, 0, 3, 3, 3.125])
    }

    @MainActor
    func testVariableTempoSeekRetimeAndCountInUseMusicalPosition() throws {
        let song = changingTempo()
        let transport = MIDITransport()
        transport.seek(to: 1680, in: song)
        XCTAssertEqual(transport.position, 2.125, accuracy: 0.00001)
        var next = song
        next.tempoEvents.removeFirst()
        try transport.synchronize(from: song, to: next)
        XCTAssertEqual(transport.position, 1.625, accuracy: 0.00001)
        XCTAssertEqual(transport.tick(bpm: next.bpm), 1680)
        let window = PlaybackWindow(end: song.endTick, start: 1440, cycle: nil, leadInBeats: 4, song: song)
        XCTAssertEqual(window.tick(atBeat: 0), -480)
        XCTAssertEqual(window.beat(at: 1440), 5)
        XCTAssertEqual(window.tick(atBeat: 5.25), 1680)
    }
}

extension MIDIExpressionTests {
    func testMeterSwitchesAccentDownbeatsAndKeepTempoThroughCycleAndPreroll() throws {
        let meter = MIDIMeter(4, 4, changes: [
            .init(tick: 1920, meter: MIDIMeter(7, 8)),
            .init(tick: 3600, meter: MIDIMeter(3, 4))
        ])
        var song = MIDIComposition(bars: 3, notes: [
            MIDINote(pitch: 63, startTick: 1800, durationTicks: 2100)
        ], meter: meter)
        song.tempoEvents = [.init(tick: 1920, bpm: 60), .init(tick: 3600, bpm: 120)]
        XCTAssertEqual(song.endTick, 5040)
        XCTAssertEqual(song.duration, 7, accuracy: 1e-9)
        XCTAssertEqual(meter.leadStart(before: 3600, beats: 7), 1920)
        XCTAssertEqual(meter.leadStart(before: 3600, beats: 11), 0)
        XCTAssertEqual(meter.leadStart(before: 2160, beats: 6), -480)
        XCTAssertEqual(meter.leadStart(before: 2040, beats: 1), 1680)
        let cycle = 1440..<4560
        let (engine, sequence, _) = try MIDITransport.makeGraph(song, cycle: cycle)
        defer { engine.stop() }
        let click = try MIDITransport.addClick(to: sequence, engine: engine, range: cycle,
                                               loop: true, countIn: 0, song: song)
        var times = [Double](), accents = [Double]()
        click.enumerateEvents(in: AVMakeBeatRange(0, 20)) { event, time, _ in
            guard let note = event as? AVMIDINoteEvent else { return }
            times.append(time.pointee)
            if note.key == 76 { accents.append(time.pointee) }
        }
        XCTAssertEqual(times, (0...9).map(Double.init))
        XCTAssertEqual(accents, [1, 8])
        XCTAssertEqual(click.loopRange.length, 10, accuracy: 1e-8)
        let lead = PlaybackWindow(end: song.endTick, start: 3600, cycle: nil, leadInBeats: 7, meter: meter, song: song)
        XCTAssertEqual(lead.range.lowerBound, 1920)
        XCTAssertEqual(lead.beat(at: 3600), 7, accuracy: 1e-8)
    }

    func testMeterEditingPreservesRegionLengthsAndRebasesSelectionAcrossShortBars() throws {
        let note = MIDINote(pitch: 60, startTick: 100, durationTicks: 5500)
        var song = MIDIComposition(bars: 4, notes: [note])
        let region = try XCTUnwrap(song.current.regions.first)
        XCTAssertTrue(song.setSignature(MIDIMeter(7, 8), at: 1920))
        XCTAssertTrue(song.setSignature(MIDIMeter(3, 4), at: 3600))
        XCTAssertEqual(song.current.regions.first?.ticks, region.ticks)
        XCTAssertEqual(song.notes, [note])
        let cut = try XCTUnwrap(song.excerpt(in: 2200..<4300))
        XCTAssertEqual(cut.meter.at(0), MIDIMeter(7, 8))
        XCTAssertEqual(cut.meter.tick(atBar: 1), 1400)
        XCTAssertEqual(cut.meter.position(1400), "2.1")
        XCTAssertEqual(cut.meter.at(1400), MIDIMeter(3, 4))
        let imported = try MIDIComposition.readMIDI(cut.midiData(endTick: 2100))
        XCTAssertEqual(imported.meter, cut.meter)
        XCTAssertEqual(imported.notes.first?.durationTicks, 2100)
        XCTAssertFalse(song.moveSignature(from: 1920, to: 3600))
        XCTAssertTrue(song.moveSignature(from: 3600, to: 5280))
        XCTAssertEqual(song.meter.position(5280), "4.1")
        XCTAssertTrue(song.setSignature(nil, at: 1920))
        XCTAssertEqual(song.meter.at(5279), .common)
        XCTAssertEqual(song.current.regions.first?.ticks, region.ticks)
        XCTAssertEqual(song.notes, [note])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }
}

extension MIDIExpressionTests {
    func testKeyMarkerEditsTargetTheClickedBarAndRejectCollisions() throws {
        var song = MIDIComposition(bars: 4)
        let first = MIDIKeySignature(fifths: 0, minor: false)
        let second = MIDIKeySignature(fifths: 2, minor: true)
        song.setKey(first, at: 0)
        song.setKey(second, at: 1920)
        let analysis = KeyAnalysis(song: song, playhead: 100, notes: [], time: nil, regions: [], target: 1920)
        XCTAssertEqual(analysis.target, 1920)
        XCTAssertEqual(analysis.playhead, 100)
        let original = song
        XCTAssertFalse(song.moveKey(from: 1920, to: 0))
        XCTAssertFalse(song.moveKey(from: 1920, to: song.endTick))
        XCTAssertFalse(song.moveKey(from: 100, to: 3840))
        XCTAssertEqual(song, original)
        XCTAssertTrue(song.moveKey(from: 1920, to: 3840))
        XCTAssertEqual(song.key(at: 3839), first)
        XCTAssertEqual(song.key(at: 3840), second)
        song.setKey(nil, at: 3840)
        XCTAssertEqual(song.key(at: 3840), first)
    }
}

extension MIDIExpressionTests {
    @MainActor
    func testMarkerOnlyUndoAndMultitrackSectionClipping() throws {
        let grid = MIDIMeter(4, 4, changes: [.init(tick: 1920, meter: MIDIMeter(7, 8))])
        var song = MIDIComposition(bars: 4, notes: [
            .init(pitch: 60, startTick: 1440, durationTicks: 960),
            .init(pitch: 64, startTick: 3600, durationTicks: 120)
        ], meter: grid)
        var bass = MIDITrack(notes: [.init(pitch: 40, startTick: 3360, durationTicks: 960)])
        bass.program = 33
        bass.name = "Bass"
        song.tracks += [bass, MIDITrack()]
        song.tempoEvents = [.init(tick: 1920, bpm: 90)]
        song.setMarker("Intro", at: 0)
        song.setMarker("벌스", at: 1920)
        song.setMarker("Outro", at: 3600)
        let workspace = MIDIWorkspace(song)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        workspace.composition.setMarker("후렴", at: 1920)
        manager.endUndoGrouping()
        manager.undo()
        XCTAssertEqual(workspace.composition, song)
        manager.redo()
        let section = try XCTUnwrap(workspace.composition.markerExcerpt(at: 2100))
        XCTAssertEqual(section.markers, [.init(tick: 0, name: "후렴")])
        XCTAssertEqual(section.meter, MIDIMeter(7, 8))
        XCTAssertEqual(section.bpm, 90)
        XCTAssertEqual(section.endTick, 1680)
        let result = try MIDIComposition.readMIDI(section.midiData())
        XCTAssertEqual(result.tracks.count, 2)
        XCTAssertEqual(result.tracks.map(\.program), [0, 33])
        XCTAssertEqual(result.markers, section.markers)
        XCTAssertEqual(result.tracks.flatMap(\.notes).map(\.startTick), [0, 1440])
        XCTAssertEqual(result.tracks.flatMap(\.notes).map(\.durationTicks), [480, 240])
        XCTAssertNil(song.markerExcerpt(at: -1))
    }
}
