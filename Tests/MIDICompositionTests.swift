import CoreMIDI
import AVFoundation
import SwiftUI
import XCTest
@testable import Resona

final class MIDICompositionTests: XCTestCase {
    func testTempoAndKeyExportSharesOneDeltaClockAndStopsAtCut() throws {
        var song = MIDIComposition(bars: 1, notes: [.init(pitch: 60, startTick: 0)])
        song.tempoEvents = [.init(tick: 0, microseconds: 500_001), .init(tick: 360, bpm: 60),
                            .init(tick: 720, bpm: 120), .init(tick: 960, bpm: 75)]
        song.setKey(.init(fifths: 2, minor: false), at: 120)
        song.setKey(.init(fifths: -3, minor: true), at: 360)
        song.setKey(.init(fifths: 0, minor: false), at: 480)
        song.setKey(.init(fifths: 4, minor: true), at: 960)
        let data = song.midiData(endTick: 960)
        // Compare raw conductor events independently of the metadata reader.
        let conductor = Data([
            0, 0xff, 0x51, 3, 7, 0xa1, 0x21,
            0, 0xff, 0x58, 4, 4, 2, 24, 8,
            120, 0xff, 0x59, 2, 2, 0,
            0x81, 0x70, 0xff, 0x51, 3, 0x0f, 0x42, 0x40,
            0, 0xff, 0x59, 2, 0xfd, 1,
            120, 0xff, 0x59, 2, 0, 0,
            0x81, 0x70, 0xff, 0x51, 3, 7, 0xa1, 0x20,
            0, 0xff, 0x2f, 0
        ])
        XCTAssertEqual(data.dropFirst(22).prefix(conductor.count), conductor)
        let imported = try MIDIComposition.readMIDI(data)
        XCTAssertEqual(imported.tempoEvents, Array(song.tempoEvents.dropLast()))
        XCTAssertEqual(imported.keyChanges, Array(song.keyChanges.dropLast()))
    }

    func testTempoAndKeyChaseAcrossTimeNoteAndRegionExports() throws {
        let note = MIDINote(pitch: 64, startTick: 360, durationTicks: 720)
        let block = MIDIRegion(startTick: 360, durationTicks: 720)
        var song = MIDIComposition(bpm: 90, bars: 1, notes: [note], meter: MIDIMeter(7, 8))
        song.current.regionLayout = [block]
        song.tempoEvents = [.init(tick: 240, microseconds: 500_001), .init(tick: 600, bpm: 75),
                            .init(tick: 1080, bpm: 180)]
        let minor = MIDIKeySignature(fifths: -1, minor: true)
        let major = MIDIKeySignature(fifths: 3, minor: false)
        song.setKey(minor, at: 120)
        song.setKey(major, at: 720)
        song.setKey(minor, at: 1080)
        let notes = try XCTUnwrap(RollNotes(song, ids: [note.id]))
        let key = RegionKey(track: song.current.id, region: block.id)
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: [key]))
        for selection in [song.excerpt(in: block.ticks), notes.excerpt(in: song), group.excerpt(in: song)] {
            let excerpt = try XCTUnwrap(selection)
            let imported = try MIDIComposition.readMIDI(excerpt.midiData(endTick: block.durationTicks))
            for result in [excerpt, imported] {
                XCTAssertEqual(result.meter, song.meter)
                XCTAssertEqual(result.bpm, 120)
                XCTAssertEqual(result.tempoEvents, [.init(tick: 0, microseconds: 500_001), .init(tick: 240, bpm: 75)])
                XCTAssertEqual(result.keyChanges, [.init(tick: 0, key: minor), .init(tick: 360, key: major)])
                XCTAssertEqual(result.notes.first?.startTick, 0)
                XCTAssertEqual(result.notes.first?.durationTicks, 720)
                XCTAssertEqual(result.tempoMap.seconds(at: 720),
                               song.tempoMap.seconds(at: 1080) - song.tempoMap.seconds(at: 360), accuracy: 1e-12)
            }
        }
    }

    @MainActor
    func testTempoOnlyEditsUndoAndChangingOpeningBPMPreservesLaterEvents() throws {
        let workspace = MIDIWorkspace(MIDIComposition())
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        let changes: [MIDITempoPoint] = [.init(tick: 0, microseconds: 500_001), .init(tick: 480, bpm: 80)]
        manager.beginUndoGrouping()
        workspace.composition.tempoEvents = changes
        manager.endUndoGrouping()
        XCTAssertTrue(MIDIProjectSession().hasChanges(workspace.composition))
        manager.undo()
        XCTAssertTrue(workspace.composition.tempoEvents.isEmpty)
        manager.redo()
        XCTAssertEqual(workspace.composition.tempoEvents, changes)
        var edited = workspace.composition
        edited.bpm = 120
        XCTAssertEqual(edited.tempoEvents, changes)
        edited.bpm = 90
        XCTAssertEqual(edited.tempoEvents, [changes[1]])
        XCTAssertEqual(edited.tempoMap.microseconds(at: 0), 666_667)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(edited).data()).composition, edited)
    }

    func testTempoMapConvertsAcrossChangesAndNegativeCountIn() {
        let map = MIDITempoMap(bpm: 120, events: [
            .init(tick: 480, bpm: 60), .init(tick: 960, microseconds: 333_337)
        ])
        XCTAssertEqual(map.bpm(at: 479), 120)
        XCTAssertEqual(map.bpm(at: 480), 60)
        XCTAssertEqual(map.bpm(at: 960), 180)
        XCTAssertEqual(map.microseconds(at: 960), 333_337)
        XCTAssertEqual(map.seconds(at: -960), -1)
        XCTAssertEqual(map.seconds(at: 720), 1)
        XCTAssertEqual(map.seconds(at: 1440), 1.833337, accuracy: 1e-12)
        for tick in [-960.0, -0.25, 0, 479.9, 480, 480.1, 959.75, 960, 1000.25, 20_000] {
            XCTAssertEqual(map.tick(at: map.seconds(at: tick)), tick, accuracy: 1e-8)
        }
        let canonical = MIDITempoMap(bpm: 90, events: [.init(tick: 480, bpm: 123)])
        XCTAssertEqual(canonical.seconds(at: 960), 60.0 / 90 + 60.0 / 123, accuracy: 1e-12)
        XCTAssertEqual(canonical.microseconds(at: 0), 666_667)
    }

    private func signatureFile(_ tracks: [[UInt8]]) -> Data {
        var data = Data([77, 84, 104, 100, 0, 0, 0, 6, 0, 1, 0, UInt8(tracks.count), 3, 192])
        for track in tracks {
            data.append(contentsOf: [77, 84, 114, 107])
            for shift in [24, 16, 8, 0] {
                data.append(UInt8(truncatingIfNeeded: (track.count + 4) >> shift))
            }
            data.append(contentsOf: track)
            data.append(contentsOf: [0, 255, 47, 0])
        }
        return data
    }

    func testMarkerOffsetsAndExclusiveEndAcrossTimeRegionAndRollExports() throws {
        let a = MIDINote(pitch: 60, startTick: 480, durationTicks: 420)
        let b = MIDINote(pitch: 67, startTick: 840, durationTicks: 241)
        let left = MIDIRegion(startTick: 360, durationTicks: 540)
        let right = MIDIRegion(startTick: 780, durationTicks: 301)
        var song = MIDIComposition(bars: 1, notes: [a])
        song.current.regionLayout = [left]
        song.tracks.append(MIDITrack(notes: [b]))
        song.tracks[1].regionLayout = [right]
        song.markers = [.init(tick: 300, name: "Before"), .init(tick: 720, name: "후렴"),
                        .init(tick: 1080, name: "B"), .init(tick: 1081, name: "After")]
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: [
            .init(track: song.tracks[0].id, region: left.id), .init(track: song.tracks[1].id, region: right.id)
        ]))
        let notes = try XCTUnwrap(RollNotes(song, ids: [a.id, b.id]))
        XCTAssertEqual(group.ticks, 360..<1081)
        XCTAssertEqual(notes.ticks, 480..<1081)

        func check(_ selection: MIDIComposition?, start: Int, firstDelta: [UInt8]) throws {
            let excerpt = try XCTUnwrap(selection)
            let expected = [MIDIMarker(tick: 720 - start, name: "후렴"), MIDIMarker(tick: 1080 - start, name: "B")]
            XCTAssertEqual(excerpt.markers, expected)
            let data = excerpt.midiData(endTick: 1081 - start)
            // Both labels must occur once on the conductor, 360 ticks apart, then end-of-track.
            var events = Data(firstDelta + [0xff, 6, 6])
            events.append(contentsOf: "후렴".utf8)
            events.append(contentsOf: [0x82, 0x68, 0xff, 6, 1, 66, 0, 0xff, 0x2f, 0])
            XCTAssertNotNil(data.range(of: events))
            XCTAssertEqual(try MIDIComposition.readMIDI(data).markers, expected)
        }
        try check(song.excerpt(in: 413..<1081), start: 413, firstDelta: [0x82, 0x33])
        try check(group.excerpt(in: song), start: 360, firstDelta: [0x82, 0x68])
        try check(notes.excerpt(in: song), start: 480, firstDelta: [0x81, 0x70])
    }

    func testMarkerImportPrefersConductorAndKeepsDistributedUTF8Labels() throws {
        var conductor: [UInt8] = [0, 255, 6, 1, 65, 0, 255, 6, 6]
        conductor += "도입".utf8
        conductor += [0x87, 0x40, 255, 6, 6]
        conductor += "후렴".utf8
        let track: [UInt8] = [
            0, 255, 6, 1, 66, 0, 0x90, 60, 100,
            0x83, 0x60, 255, 6, 4, 70, 105, 108, 108,
            0x83, 0x60, 255, 6, 1, 67, 0, 0x80, 60, 0
        ]
        let expected = [MIDIMarker(tick: 0, name: "도입"), MIDIMarker(tick: 240, name: "Fill"),
                        MIDIMarker(tick: 480, name: "후렴")]
        let imported = try MIDIComposition.readMIDI(signatureFile([conductor, track]))
        XCTAssertEqual(imported.markers, expected)
        let data = imported.midiData()
        var marker = Data([255, 6, 6])
        marker.append(contentsOf: "후렴".utf8)
        XCTAssertNotNil(data.range(of: marker))
        XCTAssertEqual(try MIDIComposition.readMIDI(data).markers, expected)
        XCTAssertEqual(try imported.midiData(endTick: 480).midiSignatures().markers, Array(expected.prefix(2)))
    }

    func testMarkerImportBoundsUTF8BeforeLegacyFallbackAndSkipsEmbeddedBytes() throws {
        // A plus 90 three-byte syllables. The 255-byte limit lands inside a scalar.
        var track: [UInt8] = [0, 255, 6, 0x82, 0x0f, 65]
        track += String(repeating: "한", count: 90).utf8
        track += [2, 255, 1, 4, 255, 6, 1, 88, 2, 255, 6, 4, 67, 97, 102, 0xe9,
                  2, 255, 6, 6, 9, 65, 13, 66, 10, 0]
        let markers = try signatureFile([track]).midiSignatures().markers
        XCTAssertEqual(markers.map(\.tick), [0, 2, 3])
        XCTAssertEqual(markers.first?.name, "A" + String(repeating: "한", count: 84))
        XCTAssertEqual(markers.dropFirst().first?.name, "Café")
        XCTAssertTrue(markers.allSatisfy { $0.name.utf8.count <= 255 &&
            $0.name.rangeOfCharacter(from: .controlCharacters) == nil })
        let empty = try signatureFile([[0, 255, 6, 0]]).midiSignatures().markers
        XCTAssertEqual(empty, [MIDIMarker(tick: 0, name: "")])
        XCTAssertThrowsError(try signatureFile([[0, 255, 6, 127, 65]]).midiSignatures())
    }

    func testMarkerExportUsesVariableLengthUTF8AndInterleavesWithSignatures() throws {
        let label = String(repeating: "곡", count: 85)
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 480, meter: MIDIMeter(3, 4))])
        var song = MIDIComposition(bars: 2, notes: [.init(pitch: 65, startTick: 0)], meter: meter)
        song.tempoEvents = [.init(tick: 480, bpm: 90)]
        song.setKey(.init(fifths: -2, minor: true), at: 480)
        XCTAssertEqual(song.endTick, 1920)
        XCTAssertTrue(song.setMarker(label, at: 480))
        XCTAssertTrue(song.setMarker("끝", at: song.endTick - 1))
        XCTAssertFalse(song.setMarker("Outside", at: song.endTick))
        XCTAssertEqual(try song.midiData(endTick: 1919).midiSignatures().markers, [MIDIMarker(tick: 480, name: label)])
        let bytes = song.midiData()
        var event = Data([255, 6, 0x81, 0x7f])
        event.append(contentsOf: label.utf8)
        XCTAssertNotNil(bytes.range(of: event))
        let imported = try MIDIComposition.readMIDI(bytes)
        XCTAssertEqual(imported.markers, song.markers)
        XCTAssertEqual(imported.tempoEvents, song.tempoEvents)
        XCTAssertEqual(imported.keyChanges, song.keyChanges)
        XCTAssertEqual(imported.meter, song.meter)
    }

    func testTempoMetadataMergesTracksAndPreservesExactQuarterDurations() throws {
        let opening: [UInt8] = [0, 0xff, 0x51, 3, 7, 0xa1, 0x21]
        let later: [UInt8] = [0x87, 0x40, 0xff, 0x51, 3, 0x0f, 0x42, 0x40]
        let replacement: [UInt8] = [0x87, 0x40, 0xff, 0x51, 3, 7, 0xa1, 0x20]
        let parsed = try signatureFile([opening + later + later, replacement]).midiSignatures()
        XCTAssertEqual(parsed.bpm, 120)
        XCTAssertEqual(parsed.tempos, [.init(tick: 0, microseconds: 500_001),
                                       .init(tick: 480, bpm: 120), .init(tick: 960, bpm: 60)])
        let delayed = try signatureFile([later]).midiSignatures()
        XCTAssertEqual(delayed.bpm, 120)
        XCTAssertEqual(delayed.tempos, [.init(tick: 480, bpm: 60)])
        let canonical: [UInt8] = [0, 255, 81, 3, 10, 44, 43]
        let constant = try signatureFile([opening + canonical]).midiSignatures()
        XCTAssertEqual(constant.bpm, 90)
        XCTAssertTrue(constant.tempos.isEmpty)
        XCTAssertThrowsError(try signatureFile([[0, 255, 81, 3, 0, 0, 0]]).midiSignatures())
        XCTAssertThrowsError(try signatureFile([[0, 255, 81, 2, 1, 2]]).midiSignatures())
    }

    func testTempoCopyChasesExactOpeningAndExcludesRightBoundary() {
        var song = MIDIComposition()
        song.tempoEvents = [.init(tick: 240, microseconds: 500_001), .init(tick: 480, bpm: 75),
                            .init(tick: 960, bpm: 90)]
        var excerpt = MIDIComposition(bpm: 100)
        excerpt.copyTempo(from: song, in: 360..<960)
        XCTAssertEqual(excerpt.bpm, 120)
        XCTAssertEqual(excerpt.tempoEvents, [.init(tick: 0, microseconds: 500_001), .init(tick: 120, bpm: 75)])
        XCTAssertEqual(excerpt.tempoMap.seconds(at: 600),
                       song.tempoMap.seconds(at: 960) - song.tempoMap.seconds(at: 360), accuracy: 1e-12)
        excerpt.copyTempo(from: song, in: 480..<960)
        XCTAssertEqual(excerpt.bpm, 75)
        XCTAssertTrue(excerpt.tempoEvents.isEmpty)
    }

    func testTempoProjectVersionRoundTripAndBounds() throws {
        var song = MIDIComposition(bars: 1, notes: [.init(pitch: 60, startTick: 0)], meter: MIDIMeter(7, 8))
        song.tempoEvents = [.init(tick: 0, microseconds: 500_001), .init(tick: 1679, bpm: 75)]
        let data = try MIDIProject(song).data()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 11)
        XCTAssertEqual(try MIDIProject.read(data).composition, song)
        object["version"] = 10
        XCTAssertThrowsError(try MIDIProject.read(JSONSerialization.data(withJSONObject: object)))
        let imported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(imported.tempoEvents, song.tempoEvents)
        let invalid: [[MIDITempoPoint]] = [
            [.init(tick: 0, bpm: 120)], [.init(tick: 0, microseconds: 600_001)],
            [.init(tick: -1, bpm: 60)], [.init(tick: 1680, bpm: 60)],
            [.init(tick: 1, bpm: 60), .init(tick: 1, bpm: 75)],
            [.init(tick: 2, bpm: 60), .init(tick: 1, bpm: 75)],
            [.init(tick: 10, bpm: 3)], [.init(tick: 10, bpm: 1000)]
        ]
        for points in invalid {
            song.tempoEvents = points
            XCTAssertThrowsError(try MIDIProject(song).data())
            let malformed = try JSONEncoder().encode(song)
            XCTAssertThrowsError(try JSONDecoder().decode(MIDIComposition.self, from: malformed))
        }
    }

    func testRollGridUsesQuarterZoomAndMeterBeats() {
        for meter in [MIDIMeter(2, 2), .common, MIDIMeter(7, 8), MIDIMeter(1, 16)] {
            let song = MIDIComposition(bars: 3, meter: meter)
            let grid = MIDIRollGrid(song: song, beatWidth: 36)
            XCTAssertEqual(grid.beatWidth, 144 / Double(meter.denominator))
            XCTAssertEqual(grid.width, Double(song.endTick) * 36 / 480)
            XCTAssertEqual(grid.beatsPerBar, meter.numerator)
            XCTAssertEqual(grid.beatCount, 3 * meter.numerator)
            XCTAssertEqual(grid.visibleBeats(scrollX: 0, width: grid.width), 0..<(grid.beatCount + 1))
        }
    }

    func testRollGridHandlesOverscrollAndTerminalBarLine() {
        let song = MIDIComposition(bars: 1024, meter: MIDIMeter(16, 2))
        let grid = MIDIRollGrid(song: song, beatWidth: 40)
        XCTAssertEqual(grid.width, 1_310_720)
        XCTAssertEqual(grid.visibleBeats(scrollX: 90, width: 150), 1..<4)
        XCTAssertEqual(grid.visibleBeats(scrollX: -15, width: 90), 0..<1)
        XCTAssertEqual(grid.visibleBeats(scrollX: grid.width - 1, width: 100), 16383..<16385)
        XCTAssertEqual(grid.visibleBeats(scrollX: grid.width, width: 100), 16384..<16385)
        XCTAssertTrue(grid.visibleBeats(scrollX: grid.width + 1, width: 100).isEmpty)
        XCTAssertTrue(grid.visibleBeats(scrollX: -500, width: 100).isEmpty)
        XCTAssertTrue(grid.visibleBeats(scrollX: .greatestFiniteMagnitude, width: 1).isEmpty)
        XCTAssertTrue(grid.visibleBeats(scrollX: 0, width: 0).isEmpty)
        XCTAssertTrue(MIDIRollGrid(song: song, beatWidth: 0).visibleBeats(scrollX: 0, width: 100).isEmpty)
    }

    func testMeterPositionsAndValidation() throws {
        let meter = MIDIMeter(7, 8)
        XCTAssertEqual(meter.title, "7/8")
        XCTAssertEqual(meter.beatTicks, 240)
        XCTAssertEqual(meter.barTicks, 1680)
        XCTAssertEqual(meter.position(1679), "1.7 +239t")
        XCTAssertEqual(meter.position(1680), "2.1")
        XCTAssertEqual(meter.position(1710), "2.1 +30t")
        XCTAssertEqual(MIDIMeter.maxBarTicks, 15360)
        for (n, d) in [(0, 4), (17, 4), (2, 0), (4, 3), (3, 32)] {
            let data = try JSONEncoder().encode(["numerator": n, "denominator": d])
            XCTAssertThrowsError(try JSONDecoder().decode(MIDIMeter.self, from: data))
        }
    }

    func testDistributedKeyAndMeterEventsMergeWithConductorPriority() throws {
        // 960 PPQ. Track 0 changes its key twice at one tick. Track 1 supplies
        // missing keys and a meter change. Track 2 carries the note and final key.
        let conductor: [UInt8] = [
            0, 255, 88, 4, 4, 2, 24, 8, 0, 255, 89, 2, 0, 0,
            0x87, 0x40, 255, 89, 2, 3, 0, 0, 255, 89, 2, 4, 1
        ]
        let signatures: [UInt8] = [
            0, 255, 89, 2, 0xfc, 1, 0x83, 0x60, 255, 89, 2, 1, 0,
            0x83, 0x60, 255, 88, 4, 7, 3, 12, 8, 0, 255, 89, 2, 0, 0,
            0x83, 0x60, 255, 89, 2, 0xff, 0
        ]
        let notes: [UInt8] = [
            0, 0x90, 60, 100, 0x83, 0x60, 255, 89, 2, 2, 0,
            0x83, 0x60, 255, 88, 4, 7, 3, 12, 8, 0x83, 0x60, 0x80, 60, 0,
            0x83, 0x60, 255, 89, 2, 2, 1
        ]
        let data = signatureFile([conductor, signatures, notes])
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 480, meter: MIDIMeter(7, 8))])
        let keys: [KeyChange] = [
            .init(tick: 0, key: .init(fifths: 0, minor: false)),
            .init(tick: 240, key: .init(fifths: 1, minor: false)),
            .init(tick: 480, key: .init(fifths: 4, minor: true)),
            .init(tick: 720, key: .init(fifths: -1, minor: false)),
            .init(tick: 960, key: .init(fifths: 2, minor: true))
        ]
        let imported = try MIDIComposition.readMIDI(data)
        XCTAssertEqual(imported.keyChanges, keys)
        XCTAssertEqual(imported.meter, meter)
        XCTAssertEqual(imported.notes.first?.durationTicks, 720)
        let exported = try imported.midiData().midiSignatures()
        XCTAssertEqual(exported.keys, keys)
        XCTAssertEqual(exported.meter, meter)
    }

    func testMeterMetadataScansTracksAndRunningStatus() throws {
        let events: [UInt8] = [0, 0x90, 60, 88, 0, 62, 82, 0, 0xC0, 4, 0, 5,
                               0, 0xFF, 1, 7, 0xFF, 0x58, 4, 5, 2, 24, 8,
                               0, 0xF0, 5, 0xFF, 0x58, 4, 3, 0xF7]
        let seven: [UInt8] = [0, 0xFF, 0x58, 4, 7, 3, 12, 8]
        let later: [UInt8] = [0x81, 0x70] + Array(seven.dropFirst())
        let four: [UInt8] = [0, 0xFF, 0x58, 4, 4, 2, 24, 8]
        XCTAssertEqual(try signatureFile([events]).midiMeter(), .common)
        let reset = MIDIMeterChange(tick: 120, meter: MIDIMeter(7, 8))
        XCTAssertEqual(try signatureFile([events, events + seven + later]).midiMeter(),
                       MIDIMeter(7, 8, changes: [reset]))
        let changed = MIDIMeter(4, 4, changes: [reset])
        XCTAssertEqual(try signatureFile([four + later]).midiMeter(), changed)
        XCTAssertEqual(try signatureFile([later]).midiMeter(), changed)
        XCTAssertEqual(try signatureFile([later, four]).midiMeter(), changed)
        let downbeat: [UInt8] = [0x9e, 0] + Array(four.dropFirst())
        XCTAssertEqual(try signatureFile([four + downbeat]).midiMeter(), .common)
        let invalid: [[[UInt8]]] = [
            [seven, four], [seven + four], [[0, 255, 88, 4, 0, 2, 24, 8]],
            [[0, 255, 88, 4, 4, 255, 24, 8]], [[0, 255, 88, 2, 4, 2]]
        ]
        for tracks in invalid {
            XCTAssertThrowsError(try signatureFile(tracks).midiMeter()) { error in
                guard case MIDIComposition.ImportError.unsupportedMeter = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }
        }
    }

    func testMeterTimelineShortBarsEditsAndExcerpts() throws {
        let meter = MIDIMeter(3, 4, changes: [
            .init(tick: 1440, meter: MIDIMeter(7, 8)), .init(tick: 3360, meter: MIDIMeter(2, 4))
        ])
        XCTAssertEqual((0...5).map { meter.tick(atBar: $0) }, [0, 1440, 3120, 3360, 4320, 5280])
        XCTAssertEqual(meter.range(ofBar: 2), 3120..<3360)
        XCTAssertEqual(meter.bar(at: -1), -1)
        XCTAssertEqual(meter.at(-1), MIDIMeter(3, 4))
        XCTAssertEqual(meter.position(1710), "2.2 +30t")
        XCTAssertEqual(meter.position(3359), "3.1 +239t")
        XCTAssertEqual(meter.position(3360), "4.1")
        XCTAssertEqual(meter.bars(covering: 0), 0)
        XCTAssertEqual(meter.bars(covering: 3360), 3)
        XCTAssertEqual(meter.bars(covering: 3361), 4)
        XCTAssertEqual(meter.excerpt(in: 1440..<3360), MIDIMeter(7, 8))
        XCTAssertEqual(meter.excerpt(in: 1920..<4000),
                       MIDIMeter(7, 8, changes: [.init(tick: 1440, meter: MIDIMeter(2, 4))]))
        let inserted = try XCTUnwrap(meter.setting(.common, at: 120))
        XCTAssertEqual(inserted.changes.map(\.tick), [120, 1440, 3360])
        XCTAssertEqual(inserted.changeBeats, [1, 4, 12])
        XCTAssertEqual(inserted.setting(nil, at: 120), meter)
        XCTAssertEqual(meter.setting(.common, at: 0)?.changes, meter.changes)
        XCTAssertEqual(meter.setting(.common, at: 1440)?.at(1440), MIDIMeter.common)
        XCTAssertNil(meter.setting(nil, at: 0))
        XCTAssertNil(meter.setting(meter, at: 480))
        XCTAssertNil(MIDIMeter.common.setting(MIDIMeter(2, 4), at: 1024 * 1920))
        let limit = try XCTUnwrap(MIDIMeter.common.setting(MIDIMeter(2, 4), at: 1023 * 1920))
        XCTAssertEqual(limit.tick(atBar: 1024), 1023 * 1920 + 960)
    }

    func testMeterDragSnapsShortCellsInBothDirectionsWithoutLosingOffsets() {
        let meter = MIDIMeter(7, 8)
        XCTAssertEqual(meter.dragDelta(119.9, from: 1440, step: 480), 0)
        XCTAssertEqual(meter.dragDelta(120, from: 1440, step: 480), 240)
        XCTAssertEqual(meter.dragDelta(-119.9, from: 1680, step: 480), 0)
        XCTAssertEqual(meter.dragDelta(-120, from: 1680, step: 480), -240)
        XCTAssertEqual(meter.dragDelta(240, from: 1457, step: 480), 240)
        XCTAssertEqual(meter.dragDelta(-240, from: 1697, step: 480), -240)
        XCTAssertEqual(meter.dragDelta(720, from: 1457, step: 480), 720)
        XCTAssertEqual(meter.dragDelta(-720, from: 2177, step: 480), -720)
        XCTAssertEqual(MIDIMeter.common.dragDelta(240, from: 125, step: 480), 480)
        XCTAssertEqual(MIDIMeter.common.dragDelta(-240, from: 605, step: 480), -480)
    }

    func testMeterDragTargetsOffGridChangeAndBounds() {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 701, meter: MIDIMeter(3, 8))])
        XCTAssertEqual(meter.dragDelta(110, from: 480, step: 480), 0)
        XCTAssertEqual(meter.dragDelta(110.5, from: 480, step: 480), 221)
        XCTAssertEqual(meter.dragDelta(-110.5, from: 701, step: 480), -221)
        XCTAssertEqual(meter.dragDelta(720, from: 701, step: 480), 720)
        XCTAssertEqual(meter.dragDelta(-720, from: 1421, step: 480), -720)
        XCTAssertEqual(meter.dragDelta(-2000, from: 715, step: 480), -701)
        XCTAssertEqual(meter.dragDelta(.greatestFiniteMagnitude, from: 701, step: 480),
                       meter.tick(atBar: 1024) - 701)
        XCTAssertEqual(meter.dragDelta(480, from: 0, step: 0), 0)
        XCTAssertEqual(meter.dragDelta(.nan, from: 0, step: 480), 0)
    }

    func testMeterMoveValidatesOnlyFinishedTimelineAtBarLimit() throws {
        let last = 120 + 1021 * 960
        let meter = MIDIMeter(1, 16, changes: [
            .init(tick: 120, meter: MIDIMeter(2, 4)), .init(tick: last, meter: .common)
        ])
        XCTAssertNil(meter.setting(nil, at: 120))
        let moved = try XCTUnwrap(meter.moving(from: 120, to: 240))
        XCTAssertEqual(moved.changes.map(\.tick), [240, last])
        XCTAssertEqual(moved.bar(at: last), 1023)
        XCTAssertEqual(moved.tick(atBar: 1024), last + 1920)
        XCTAssertEqual(moved.moving(from: 240, to: 120), meter)
        for invalid in [0, 120, 360, last, Int.max] {
            XCTAssertNil(meter.moving(from: 120, to: invalid))
        }
        XCTAssertNil(meter.moving(from: 0, to: 120))
        XCTAssertNil(meter.moving(from: 99, to: 240))
        var song = MIDIComposition(bars: 1024, meter: meter)
        XCTAssertTrue(song.moveSignature(from: 120, to: 240))
        XCTAssertEqual(song.meter, moved)
        XCTAssertFalse(song.moveSignature(from: 240, to: 360))
        XCTAssertEqual(song.meter, moved)
    }

    func testMeterTimelineRejectsMalformedChangesAndKeepsLegacyEncoding() throws {
        let legacy = try JSONEncoder().encode(MIDIMeter.common)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Int])
        XCTAssertEqual(object, ["numerator": 4, "denominator": 4])
        let nested = MIDIMeter(4, 4, changes: [.init(tick: 480, meter: MIDIMeter(7, 8))])
        let invalid: [[MIDIMeterChange]] = [
            [.init(tick: 0, meter: .common)], [.init(tick: -1, meter: .common)],
            [.init(tick: 120, meter: nested)], [.init(tick: Int.max, meter: .common)],
            [.init(tick: 240, meter: .common), .init(tick: 120, meter: .common)],
            [.init(tick: 240, meter: .common), .init(tick: 240, meter: .common)]
        ]
        for changes in invalid {
            var malformed: [String: Any] = ["numerator": 4, "denominator": 4]
            malformed["changes"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(changes))
            let data = try JSONSerialization.data(withJSONObject: malformed)
            XCTAssertThrowsError(try JSONDecoder().decode(MIDIMeter.self, from: data))
        }
    }

    func testMeterChangesProjectVersionAndInterleavedMIDIRoundTrip() throws {
        let meter = MIDIMeter(4, 4, changes: [
            .init(tick: 720, meter: MIDIMeter(7, 8)), .init(tick: 2400, meter: MIDIMeter(3, 4))
        ])
        var song = MIDIComposition(bars: 3, notes: [.init(pitch: 66, startTick: 960)], meter: meter)
        song.tempoEvents = [.init(tick: 480, bpm: 90), .init(tick: 720, bpm: 135)]
        song.setKey(.init(fifths: 2, minor: true), at: 720)
        let data = try MIDIProject(song).data()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 13)
        XCTAssertEqual(try MIDIProject.read(data).composition, song)
        object["version"] = 11
        XCTAssertThrowsError(try MIDIProject.read(JSONSerialization.data(withJSONObject: object)))
        let file = song.midiData()
        // At 720 all three events share a tick. The next signature is 1680 ticks later.
        let events = Data([0x81, 0x70, 0xff, 0x51, 3, 6, 0xc8, 0x1c,
                           0, 0xff, 0x58, 4, 7, 3, 12, 8,
                           0, 0xff, 0x59, 2, 2, 1,
                           0x8d, 0x10, 0xff, 0x58, 4, 3, 2, 24, 8])
        XCTAssertNotNil(file.range(of: events))
        let imported = try MIDIComposition.readMIDI(file)
        XCTAssertEqual(imported.meter, meter)
        XCTAssertEqual(imported.current.meter, meter)
        XCTAssertEqual(imported.keyChanges, song.keyChanges)
        XCTAssertEqual(imported.tempoEvents, song.tempoEvents)
        XCTAssertEqual(imported.endTick, 3840)
        let excerpt = try XCTUnwrap(song.excerpt(in: 840..<2600))
        XCTAssertEqual(excerpt.meter, MIDIMeter(7, 8, changes: [.init(tick: 1560, meter: MIDIMeter(3, 4))]))
        let restored = try MIDIComposition.readMIDI(excerpt.midiData(endTick: 1760))
        XCTAssertEqual(restored.meter, excerpt.meter)
        XCTAssertEqual(restored.bpm, 135)
        XCTAssertEqual(restored.keyChanges, excerpt.keyChanges)
        XCTAssertEqual(restored.notes.first?.startTick, 120)
        song.bars = 2
        XCTAssertThrowsError(try MIDIProject(song).data())
    }

    func testSevenEightTempoRoundsToNearestMicrosecondOnExport() throws {
        let song = MIDIComposition(bpm: 90, bars: 2, notes: [MIDINote(pitch: 60, startTick: 0)],
                                   meter: MIDIMeter(7, 8))
        let tempoAndMeter = Data([0, 0xFF, 0x51, 3, 0x0A, 0x2C, 0x2B, 0, 0xFF, 0x58, 4, 7, 3, 12, 8])
        let first = song.midiData()
        XCTAssertNotNil(first.range(of: tempoAndMeter))
        XCTAssertEqual(try MIDIComposition.readMIDI(first).midiData(), first)
    }

    func testMeterProjectVersionAndMIDIThroughLastTick() throws {
        for meter in [MIDIMeter.common, MIDIMeter(1, 16), MIDIMeter(7, 8), MIDIMeter(16, 2)] {
            let end = meter.barTicks * 2
            let note = MIDINote(pitch: 64, startTick: end - 60, durationTicks: 60)
            var song = MIDIComposition(bars: 2, notes: [note], meter: meter)
            let data = try MIDIProject(song).data()
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(object["version"] as? Int, meter == .common ? 1 : 10)
            XCTAssertEqual(try MIDIProject.read(data).composition, song)
            object["version"] = meter == .common ? 10 : 1
            XCTAssertThrowsError(try MIDIProject.read(JSONSerialization.data(withJSONObject: object)))
            let key = MIDIKeySignature(fifths: -3, minor: false)
            song.setKey(key, at: end - 1)
            song.setKey(key, at: end)
            XCTAssertEqual(song.keyChanges.map(\.tick), [end - 1])
            let imported = try MIDIComposition.readMIDI(song.midiData())
            XCTAssertEqual(imported.meter, meter)
            XCTAssertEqual(imported.current.meter, meter)
            XCTAssertEqual(imported.keyChanges, song.keyChanges)
            XCTAssertEqual(imported.notes.first?.startTick, end - 60)
            song.notes[0].durationTicks += 1
            XCTAssertThrowsError(try MIDIProject(song).data())
        }
    }

    func testMIDIInputSharedKeysAndPedals() {
        var keys = MIDIHeldKeys()
        let usb = MIDIHeldKeys.Origin(source: 1, channel: 2)
        let other = MIDIHeldKeys.Origin(source: 1, channel: 3)
        XCTAssertEqual(keys.route(.note(60, 80), from: usb), [.press(60, 80)])
        XCTAssertEqual(keys.route(.note(60, 91), from: .local), [.press(60, 91)])
        XCTAssertEqual(keys.route(.note(60, 0), from: usb), [])
        XCTAssertEqual(keys.route(.pedal(true), from: usb), [.pedal(true)])
        XCTAssertEqual(keys.route(.pedal(true), from: other), [])
        XCTAssertEqual(keys.route(.reset, from: usb), [])
        XCTAssertEqual(keys.release(source: 1), [.pedal(false)])
        XCTAssertEqual(keys.release(), [.lift(60)])
        XCTAssertEqual(keys.release(), [])
    }

    @MainActor
    func testMIDIInputVirtualSource() async throws {
        let suite = "MIDIInputTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var client = MIDIClientRef()
        var endpoint = MIDIEndpointRef()
        XCTAssertEqual(MIDIClientCreateWithBlock(suite as CFString, &client, nil), noErr)
        defer { MIDIClientDispose(client) }
        let input = MIDIInput(defaults: defaults)
        input.start()
        defer { input.stop() }
        XCTAssertNil(input.error)
        XCTAssertEqual(MIDISourceCreateWithProtocol(client, suite as CFString, ._1_0, &endpoint), noErr)
        let id = endpoint
        for _ in 0..<100 where !input.connected.contains(id) { try await Task.sleep(for: .milliseconds(20)) }
        let source = try XCTUnwrap(input.sources.first { $0.id == id })
        XCTAssertTrue(input.connected.contains(id))
        input.enable(source, false)
        XCTAssertFalse(input.connected.contains(id))
        input.stop()
        let restored = MIDIInput(defaults: defaults)
        restored.start()
        defer { restored.stop() }
        XCTAssertFalse(restored.connected.contains(id))
        restored.enable(source, true)
        XCTAssertTrue(restored.connected.contains(id))
        var keys = MIDIHeldKeys()
        var events = [MIDITake.Event]()
        let subscription = restored.events.sink { event in
            switch event {
            case .message(let origin, let action) where origin.source == id:
                XCTAssertEqual(origin.channel, 3)
                events += keys.route(action, from: origin)
            case .disconnect(id):
                events += keys.release(source: id)
            default: break
            }
        }
        defer { subscription.cancel() }
        var list = MIDIEventList()
        let words = [MIDI1UPNoteOn(0, 3, 60, 87), MIDI1UPControlChange(0, 3, 64, 127),
                     MIDI1UPNoteOn(0, 3, 60, 0), MIDI1UPControlChange(0, 3, 64, 0),
                     MIDI1UPNoteOn(0, 3, 67, 110)]
        let packet = MIDIEventListInit(&list, ._1_0)
        XCTAssertNotNil(MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, words.count, words))
        XCTAssertEqual(MIDIReceivedEventList(id, &list), noErr)
        for _ in 0..<100 where events.count < 5 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(events, [.press(60, 87), .pedal(true), .lift(60), .pedal(false), .press(67, 110)])
        XCTAssertEqual(MIDIEndpointDispose(id), noErr)
        for _ in 0..<100 where restored.connected.contains(id) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(restored.connected.contains(id))
        XCTAssertEqual(events.last, .lift(67))
    }

    func testStoppedFlashbackTimingPedalAndPhraseTimeout() throws {
        var buffer = MIDIFlashback()
        func send(_ event: MIDITake.Event, _ time: Double) {
            buffer.receive(event, now: time, bpm: 120, tick: nil, cycle: nil)
        }
        send(.pedal(true), 0)
        send(.press(60, 99), 1)
        send(.lift(60), 1.25)
        send(.press(67, 80), 1.5)
        send(.pedal(false), 1.75)
        let notes = buffer.passes(now: 2, tick: nil, playhead: 480, timed: true)[0]
        XCTAssertEqual(notes.map(\.startTick), [480, 960])
        XCTAssertEqual(notes.map(\.durationTicks), [720, 480])
        XCTAssertEqual(notes.map(\.velocity), [99, 80])
        let stack = buffer.passes(now: 2, tick: nil, playhead: 60, timed: false)[0]
        XCTAssertEqual(stack.map(\.startTick), [60, 60])
        XCTAssertEqual(stack.map(\.durationTicks), [1, 1])
        send(.lift(67), 2)
        send(.pedal(false), 22)
        send(.press(69, 85), 22)
        XCTAssertEqual(buffer.passes(now: 23, tick: nil, playhead: 0, timed: true)[0].map(\.pitch), [69])
    }

    func testFlashbackPlaybackKeepsTimelineAndProtectsExistingRegion() throws {
        var buffer = MIDIFlashback()
        buffer.receive(.press(65, 75), now: 0, bpm: 120, tick: 240, cycle: nil)
        buffer.finishPlayback(at: 720)
        let passes = buffer.passes(now: 20, tick: nil, playhead: 800, timed: true)
        var song = MIDIComposition(notes: [MIDINote(pitch: 55, startTick: 0, durationTicks: 360)])
        let original = song.current
        let id = try XCTUnwrap(song.insertFlashback(passes))
        XCTAssertEqual(song.tracks[0], original)
        XCTAssertEqual(song.active, 1)
        XCTAssertEqual(song.current.regions.first?.id, id)
        XCTAssertEqual(song.current.regions.first?.ticks, 240..<720)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        var blank = MIDIComposition()
        XCTAssertNotNil(blank.insertFlashback(passes))
        XCTAssertEqual(blank.tracks.count, 1)
        XCTAssertEqual(blank.notes, passes[0])
    }

    func testFlashbackCycleSeparatesNonemptyPassesAndClipsHeldNotes() throws {
        var buffer = MIDIFlashback()
        for tick in [2000520, 2001480] {
            buffer.receive(.press(64, 80), now: 0, bpm: 120, tick: tick, cycle: 480..<960)
        }
        let passes = buffer.passes(now: 1, tick: 2001500, playhead: 0, timed: true)
        XCTAssertEqual(passes.count, 2)
        XCTAssertEqual(passes.flatMap { $0.map(\.startTick) }, [840, 840])
        XCTAssertEqual(passes.flatMap { $0.map(\.durationTicks) }, [120, 20])
        var song = MIDIComposition()
        XCTAssertNotNil(song.insertFlashback(passes))
        XCTAssertTrue(song.tracks[1].muted)
        XCTAssertFalse(song.current.muted)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testRegionResizePreservesExistingNotesAndPersistsLength() throws {
        let saved = Data(#"{"bpm":120,"bars":8,"notes":[]}"#.utf8)
        var composition = try JSONDecoder().decode(MIDIComposition.self, from: saved)
        XCTAssertEqual(composition.resolvedRegionBars, 1)
        let note = MIDINote(pitch: 60, startTick: 1800, durationTicks: 240)
        composition.notes.append(note)
        composition.resizeRegion(to: 1)
        XCTAssertEqual(composition.resolvedRegionBars, 2)
        composition.resizeRegion(to: 4)

        let reloaded = try JSONDecoder().decode(MIDIComposition.self, from: JSONEncoder().encode(composition))
        XCTAssertEqual(reloaded.resolvedRegionBars, 4)
        XCTAssertEqual(reloaded.notes, [note])
    }

    func testRegionSectionExportsExactDuration() throws {
        let composition = MIDIComposition(notes: [MIDINote(pitch: 60, startTick: 0, durationTicks: 480)])
        let range = 120..<360
        let section = try XCTUnwrap(composition.excerpt(in: range))
        let sequencer = AVAudioSequencer(audioEngine: AVAudioEngine())
        try sequencer.load(from: section.midiData(endTick: range.count), options: [])
        XCTAssertEqual(sequencer.tracks[0].lengthInBeats, 0.5, accuracy: 0.01)
    }

    func testBarExcerptClipsNotesAtBothEdgesAndPreservesLeadingSilence() throws {
        let composition = MIDIComposition(bpm: 92, bars: 5, notes: [
            MIDINote(pitch: 55, startTick: 1440, durationTicks: 480),
            MIDINote(pitch: 60, startTick: 2040, durationTicks: 480, velocity: 73),
            MIDINote(pitch: 64, startTick: 3360, durationTicks: 960),
            MIDINote(pitch: 67, startTick: 3840, durationTicks: 480)
        ])
        let range = 1920..<3840
        let excerpt = try XCTUnwrap(composition.excerpt(in: range))
        XCTAssertEqual(excerpt.bpm, 92)
        XCTAssertEqual(excerpt.bars, 1)
        XCTAssertEqual(excerpt.notes.map(\.pitch), [60, 64])
        XCTAssertEqual(excerpt.notes.map(\.startTick), [120, 1440])
        XCTAssertEqual(excerpt.notes.map(\.durationTicks), [480, 480])
        XCTAssertEqual(excerpt.notes[0].velocity, 73)

        let clippedHead = try XCTUnwrap(composition.excerpt(in: 2160..<3840))
        XCTAssertEqual(clippedHead.notes[0].startTick, 0)
        XCTAssertEqual(clippedHead.notes[0].durationTicks, 360)
        XCTAssertNil(composition.excerpt(in: 5760..<7680))
    }

    func testNoteExcerptExcludesUnselectedNotesAndRebasesSelectedNotes() throws {
        let first = MIDINote(pitch: 60, startTick: 1920, durationTicks: 120)
        let second = MIDINote(pitch: 67, startTick: 2880, durationTicks: 240)
        let composition = MIDIComposition(bars: 2, notes: [first,
            MIDINote(pitch: 64, startTick: 2160), second])
        let excerpt = try XCTUnwrap(composition.excerpt(in: 1920..<3120, including: [first.id, second.id]))
        XCTAssertEqual(excerpt.notes.map(\.id), [first.id, second.id])
        XCTAssertEqual(excerpt.notes.map(\.startTick), [0, 960])

        let sequencer = AVAudioSequencer(audioEngine: AVAudioEngine())
        try sequencer.load(from: excerpt.midiData(), options: [])
        XCTAssertEqual(sequencer.tracks.count, 1)
        XCTAssertEqual(sequencer.tracks[0].lengthInBeats, 4, accuracy: 0.01)
    }

    func testMIDIExportIsReadableAndPreservesTempoAndNotes() throws {
        let composition = MIDIComposition(bpm: 90, bars: 2, notes: [
            MIDINote(pitch: 60, startTick: 0, durationTicks: 480),
            MIDINote(pitch: 64, startTick: 480, durationTicks: 960)
        ])
        let sequencer = AVAudioSequencer(audioEngine: AVAudioEngine())
        try sequencer.load(from: composition.midiData(), options: [])

        XCTAssertEqual(sequencer.tracks.count, 1)
        XCTAssertEqual(sequencer.tracks[0].lengthInBeats, 8, accuracy: 0.01)
        XCTAssertEqual(composition.duration, 8 * 60.0 / 90, accuracy: 0.001)
    }

    @MainActor
    func testPlaybackStartsAndStops() throws {
        let composition = MIDIComposition(bpm: 120, bars: 1, notes: [
            MIDINote(pitch: 60, startTick: 0, durationTicks: 480)
        ])
        let transport = MIDITransport()
        try transport.play(composition)
        XCTAssertTrue(transport.isPlaying)
        transport.stop()
        XCTAssertFalse(transport.isPlaying)
    }

    @MainActor
    func testWAVExportContainsAudibleStereoAudio() throws {
        let composition = MIDIComposition(bpm: 120, bars: 1, notes: [
            MIDINote(pitch: 60, startTick: 0, durationTicks: 480)
        ])
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: url) }

        try MIDITransport.renderWAV(composition, to: url)

        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.processingFormat.channelCount, 2)
        XCTAssertGreaterThan(file.length, 44_100)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                   frameCapacity: 44_100))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)
        let peak = (0..<Int(buffer.frameLength)).map { abs(samples[0][$0]) }.max() ?? 0
        XCTAssertGreaterThan(peak, 0.001)
    }
}

extension MIDICompositionTests {
    func testMultitrackFileRoundTrip() throws {
        var song = MIDIComposition(bpm: 93, bars: 5, notes: [
            MIDINote(pitch: 36, startTick: 237, durationTicks: 478, velocity: 67)
        ])
        song.current.program = 33
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 89, startTick: 1920)], program: 24))
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 42, startTick: 60)], drums: true))
        let imported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(imported.bpm, 93)
        XCTAssertEqual(imported.bars, 5)
        XCTAssertEqual(imported.tracks.map(\.program), [33, 24, 0])
        XCTAssertEqual(imported.tracks.map(\.drums), [false, false, true])
        XCTAssertEqual(imported.tracks.flatMap(\.notes).map(\.pitch), [36, 89, 42])
        XCTAssertEqual(imported.notes.first?.velocity, 67)
        XCTAssertEqual(imported.notes.first?.startTick, 237)
        XCTAssertEqual(imported.notes.first?.durationTicks, 478)
    }

    func testSingleTrackChannelSplitAndResolutionConversion() throws {
        let body: [UInt8] = [0, 0x90, 60, 100, 0, 0x91, 67, 75, 96, 0x90, 60, 0,
                             48, 0x81, 67, 0, 0, 255, 47, 0]
        let data = Data([77,84,104,100, 0,0,0,6, 0,0,0,1,0,96, 77,84,114,107, 0,0,0,UInt8(body.count)] + body)
        let song = try MIDIComposition.readMIDI(data)
        XCTAssertEqual(song.tracks.flatMap(\.notes).map(\.durationTicks), [480, 720])
        XCTAssertThrowsError(try MIDIComposition.readMIDI(Data()))
        XCTAssertThrowsError(try MIDIComposition.readMIDI(MIDIComposition().midiData()))
    }

    func testSoloMuteAndFocusedRegion() throws {
        var song = MIDIComposition(notes: [MIDINote(pitch: 60, startTick: 0)])
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 48, startTick: 0)], program: 25, solo: true))
        song.active = 1
        XCTAssertEqual(song.audibleTracks, [song.current])
        song.current.muted = true
        XCTAssertTrue(song.audibleTracks.isEmpty)
        let excerpt = try XCTUnwrap(song.excerpt(in: 0..<240))
        XCTAssertEqual(excerpt.tracks.count, 1)
        XCTAssertEqual(excerpt.current.program, 25)
        XCTAssertEqual(excerpt.notes.map(\.pitch), [48])
        XCTAssertEqual(try JSONDecoder().decode(MIDIComposition.self, from: JSONEncoder().encode(song)), song)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testLiveMixerKeepsTransportRunning() throws {
        var song = MIDIComposition(notes: [MIDINote(pitch: 60, startTick: 0)])
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 38, startTick: 0)], drums: true))
        let transport = MIDITransport()
        try transport.play(song)
        defer { transport.stop() }
        let old = song
        song.active = 1
        song.current.solo = true
        song.current.pan = 0.7
        song.current.volume = 0.5
        try transport.synchronize(from: old, to: song)
        XCTAssertTrue(transport.isPlaying)
        let mixed = song
        song.current.drums = false
        song.current.program = 24
        try transport.synchronize(from: mixed, to: song)
        XCTAssertTrue(transport.isPlaying)
        let voiced = song
        song.notes.removeAll()
        try transport.synchronize(from: voiced, to: song)
        XCTAssertTrue(transport.isPlaying)
    }
}

extension MIDICompositionTests {
    func testRecordedChordSustainRetriggerAndStop() {
        var take = MIDITake(bars: 1)
        take.receive(.press(60, 92), at: 24)
        take.receive(.press(64, 72), at: 24)
        take.receive(.pedal(true), at: 50)
        take.receive(.lift(60), at: 120)
        take.receive(.lift(64), at: 200)
        take.receive(.press(60, 108), at: 300)
        take.receive(.pedal(false), at: 480)
        XCTAssertEqual(take.snapshot(at: 600).map(\.durationTicks), [276, 456, 300])
        take.receive(.press(67, 99), at: 1920)
        let notes = take.snapshot(at: 2000)
        XCTAssertEqual(notes.map(\.durationTicks), [276, 456, 1620])
        XCTAssertEqual(notes.map(\.velocity), [92, 72, 108])
        XCTAssertEqual(notes.map(\.startTick), [24, 24, 300])
    }
}

extension MIDICompositionTests {
    func testChordEditingPreservesIntervalsAndOtherNotes() {
        let root = MIDINote(pitch: 60, startTick: 89, durationTicks: 240, velocity: 83)
        let other = MIDINote(pitch: 37, startTick: 43)
        var song = MIDIComposition(bars: 1, notes: [other, root])
        let ids = song.buildChord(from: root, quality: .minor7)
        XCTAssertEqual(song.buildChord(from: root, quality: .minor7), ids)
        XCTAssertEqual(song.notes.count, 5)
        song.quantize(ids, step: 120)
        let notes = song.notes.filter { ids.contains($0.id) }
        XCTAssertEqual(notes.map(\.pitch), [60, 63, 67, 70])
        XCTAssertTrue(notes.allSatisfy { $0.startTick == 120 && $0.velocity == 83 })
        let originals = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        song.dragNotes(originals, ticks: 2300, semitones: 20, pitchRange: 48...84, resizing: false)
        XCTAssertEqual(song.notes.dropFirst().map(\.pitch), [74, 77, 81, 84])
        XCTAssertTrue(song.notes.dropFirst().allSatisfy { $0.startTick == 1680 })
        song.dragNotes(originals, ticks: 120, semitones: 8, pitchRange: 48...84, resizing: true)
        XCTAssertTrue(song.notes.dropFirst().allSatisfy { $0.durationTicks == 360 && $0.startTick == 120 })
        XCTAssertEqual(song.notes.first, other)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testTrackHistoryAndCoalescedDrag() {
        let original = MIDIComposition(notes: [MIDINote(pitch: 60, startTick: 0)])
        let workspace = MIDIWorkspace(original)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        workspace.composition.duplicateTrack(0)
        manager.endUndoGrouping()
        XCTAssertNotEqual(workspace.composition.current.id, original.current.id)
        XCTAssertNotEqual(workspace.composition.notes.first?.id, original.notes.first?.id)
        manager.beginUndoGrouping()
        workspace.editing(true)
        workspace.composition.notes[0].pitch = 65
        workspace.composition.notes[0].pitch = 67
        workspace.editing(false)
        manager.endUndoGrouping()
        manager.undo()
        XCTAssertEqual(workspace.composition.notes.first?.pitch, 60)
        manager.undo()
        XCTAssertEqual(workspace.composition, original)
        manager.redo()
        manager.redo()
        XCTAssertEqual(workspace.composition.notes.first?.pitch, 67)
        var song = workspace.composition
        song.deleteTrack(0)
        XCTAssertEqual(song.active, 0)
        XCTAssertEqual(song.notes.first?.pitch, 67)
        song.deleteTrack(0)
        XCTAssertEqual(song.tracks.count, 1)
        XCTAssertTrue(song.notes.isEmpty)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testCycleUsesClippedEventsAndWrapsBothTracks() throws {
        var song = MIDIComposition(bpm: 120, bars: 2, notes: [
            MIDINote(pitch: 60, startTick: 200, durationTicks: 400),
            MIDINote(pitch: 70, startTick: 960)
        ])
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 64, startTick: 720, durationTicks: 480)]))
        let range = 480..<960
        let (engine, sequence, _) = try MIDITransport.makeGraph(song, cycle: range)
        defer { engine.stop() }
        XCTAssertEqual(sequence.tracks.count, 2)
        var pitches = [UInt32]()
        var starts = [Double]()
        var lengths = [Double]()
        for track in sequence.tracks {
            XCTAssertTrue(track.isLoopingEnabled)
            XCTAssertEqual(track.loopRange.length, 1, accuracy: 0.001)
            track.enumerateEvents(in: AVMakeBeatRange(0, 1)) { event, beat, _ in
                guard let note = event as? AVMIDINoteEvent else { return }
                pitches.append(note.key)
                starts.append(beat.pointee)
                lengths.append(note.duration)
            }
        }
        XCTAssertEqual(pitches, [60, 64])
        XCTAssertEqual(starts, [0, 0.5])
        XCTAssertEqual(lengths, [0.25, 0.5])
    }
}

extension MIDICompositionTests {
    func testCycleRendersRepeatedAttacksAndExcludesOutsideNotes() throws {
        let song = MIDIComposition(bpm: 120, bars: 2, notes: [
            MIDINote(pitch: 60, startTick: 960, durationTicks: 60),
            MIDINote(pitch: 90, startTick: 1920, durationTicks: 960)
        ])
        let (engine, sequence, _) = try MIDITransport.makeGraph(song, cycle: 960..<1920)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        try engine.start()
        defer { sequence.stop(); engine.stop() }
        sequence.prepareToPlay()
        try sequence.start()
        var peaks = Array(repeating: Float(0), count: 12)
        for _ in 0..<150 {
            guard engine.manualRenderingSampleTime < 132300 else { break }
            let first = Int(engine.manualRenderingSampleTime)
            let status = try engine.renderOffline(1024, to: buffer)
            if status == .cannotDoInCurrentContext { continue }
            XCTAssertEqual(status, .success)
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            for frame in 0..<Int(buffer.frameLength) where first + frame < 132300 {
                let window = (first + frame) / 11025
                peaks[window] = max(peaks[window], abs(samples[frame]))
            }
        }
        for attack in [0, 4, 8] {
            XCTAssertGreaterThan(peaks[attack], 0.001, "Peaks: \(peaks)")
            XCTAssertLessThan(peaks[attack + 3], peaks[attack] * 0.1)
        }
    }
}

extension MIDICompositionTests {
    func testRegionSplitMoveCopyAndRoundTrip() throws {
        let unit = MIDIComposition.ticksPerBar
        var song = MIDIComposition(bars: 8, notes: [
            MIDINote(pitch: 60, startTick: unit - 120, durationTicks: 360, velocity: 81),
            MIDINote(pitch: 64, startTick: unit + 480)
        ])
        let right = try XCTUnwrap(song.current.splitRegion(at: 1))
        XCTAssertEqual(song.current.regions.map(\.range), [0..<1, 1..<2])
        XCTAssertEqual(song.notes.map(\.durationTicks), [120, 240, 480])
        let before = song
        XCTAssertNil(song.current.placeRegion(right, at: 0, copy: false, limit: 8))
        XCTAssertEqual(song, before)
        XCTAssertEqual(song.current.placeRegion(right, at: 3, copy: false, limit: 8), right)
        let copy = try XCTUnwrap(song.current.placeRegion(right, at: 5, copy: true, limit: 8))
        XCTAssertNotEqual(right, copy)
        XCTAssertEqual(Set(song.notes.map(\.id)).count, 5)
        song.current.resizeRegion(right, bars: 8, limit: 8)
        XCTAssertEqual(song.current.regions.map(\.range), [0..<1, 3..<5, 5..<6])
        XCTAssertEqual(try JSONDecoder().decode(MIDIComposition.self, from: JSONEncoder().encode(song)), song)
        let midi = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(midi.notes.map(\.startTick), [unit - 120, unit*3, unit*3+480, unit*5, unit*5+480])
        let section = try XCTUnwrap(song.excerpt(in: (unit*5)..<(unit*6)))
        XCTAssertEqual(section.notes.map(\.startTick), [0, 480])
        XCTAssertEqual(section.notes.map(\.velocity), [81, 96])
        song.current.removeRegion(right)
        XCTAssertEqual(song.notes.count, 3)
        XCTAssertEqual(song.current.regions.map(\.range), [0..<1, 5..<6])
    }

    func testEmptyRegionsAndGapEdits() throws {
        var track = MIDITrack()
        track.removeRegion(track.id)
        XCTAssertTrue(track.regions.isEmpty)
        let empty = try XCTUnwrap(track.createRegion(2..<4, limit: 8))
        XCTAssertNil(track.createRegion(3..<5, limit: 8))
        track.notes.append(MIDINote(pitch: 64, startTick: 120))
        XCTAssertEqual(track.regions.map(\.range), [0..<1, 2..<4])
        track.removeRegion(empty)
        XCTAssertEqual(track.notes.count, 1)
    }
}

extension MIDICompositionTests {
    func testCrossTrackTransfersPreserveDestinationInstrumentAndRejectCollisions() throws {
        let note = MIDINote(pitch: 63, startTick: 45, durationTicks: 200, velocity: 82)
        var song = MIDIComposition(bars: 4, notes: [note])
        song.tracks.append(MIDITrack(program: 24))
        let original = try XCTUnwrap(song.current.regions.first)
        let copy = try XCTUnwrap(song.transfer(original, from: 0, to: 1, at: 0, copy: true))
        XCTAssertNotEqual(copy, original.id)
        XCTAssertNotEqual(song.notes.first?.id, note.id)
        XCTAssertEqual(song.current.program, 24)
        XCTAssertEqual(song.tracks[0].notes, [note])
        let before = song
        XCTAssertNil(song.transfer(original, from: 0, to: 1, at: 0, copy: false))
        XCTAssertNil(song.transfer(original, from: 0, to: 1, at: 4, copy: false))
        XCTAssertEqual(song, before)
        XCTAssertEqual(song.transfer(original, from: 0, to: 1, at: 2, copy: false), original.id)
        XCTAssertTrue(song.tracks[0].regions.isEmpty)
        XCTAssertTrue(song.tracks[0].notes.isEmpty)
        XCTAssertEqual(song.notes.last?.id, note.id)
        XCTAssertEqual(song.notes.last?.startTick, 3885)
        XCTAssertEqual(song.current.regions.map(\.range), [0..<1, 2..<3])
        let exported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(exported.current.program, 24)
        XCTAssertEqual(exported.notes.map(\.startTick), [45, 3885])
    }
}

extension MIDICompositionTests {
    @MainActor
    func testProjectSaveOpenAndExternalChangeProtection() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".resona")
        defer { try? FileManager.default.removeItem(at: file) }
        var song = MIDIComposition(bpm: 105, bars: 8, notes: [MIDINote(pitch: 67, startTick: 240)])
        song.current.muted = true
        song.duplicateTrack(0)
        song.current.program = 24
        song.current.pan = -0.35
        song.current.volume = 0.56
        song.current.muted = false
        song.current.solo = true
        XCTAssertNotNil(song.current.placeRegion(song.current.id, at: 4, copy: true, limit: 8))
        let session = MIDIProjectSession()
        XCTAssertTrue(session.hasChanges(song))
        try session.write(song, to: file, replacing: true)
        XCTAssertFalse(session.hasChanges(song))
        song.bpm = 110
        XCTAssertTrue(session.hasChanges(song))
        try session.write(song, to: file, replacing: false)
        let reopened = MIDIProjectSession()
        XCTAssertEqual(try reopened.open(file), song)
        song.active = 0
        XCTAssertFalse(reopened.hasChanges(song))
        let external = Data("external edits".utf8)
        try external.write(to: file)
        XCTAssertThrowsError(try reopened.write(song, to: file, replacing: false))
        XCTAssertThrowsError(try reopened.open(file))
        XCTAssertEqual(try Data(contentsOf: file), external)
        XCTAssertEqual(reopened.saved?.active, 1)
    }

    func testProjectRejectsInvalidNotesRegionsAndNewerVersions() throws {
        var song = MIDIComposition(notes: [MIDINote(pitch: 65, startTick: 100)])
        let bytes = try MIDIProject(song).data()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        json["version"] = 2
        XCTAssertThrowsError(try MIDIProject.read(JSONSerialization.data(withJSONObject: json)))
        song.notes[0].durationTicks = Int.max
        XCTAssertThrowsError(try MIDIProject(song).data())
        song.notes[0].durationTicks = 120
        song.current.regionLayout = [MIDIRegion(start: 0, bars: 2), MIDIRegion(start: 1, bars: 2)]
        XCTAssertThrowsError(try MIDIProject(song).data())
        song.current.regionLayout = [MIDIRegion(start: Int.max, bars: 2)]
        XCTAssertThrowsError(try MIDIProject(song).data())
    }

    @MainActor
    func testReplacingProjectClearsOnlyWorkspaceHistory() {
        let manager = UndoManager()
        manager.groupsByEvent = false
        let workspace = MIDIWorkspace(MIDIComposition())
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        workspace.composition.bpm = 100
        manager.endUndoGrouping()
        XCTAssertTrue(manager.canUndo)
        let fresh = MIDIComposition()
        workspace.replaceProject(fresh)
        XCTAssertFalse(manager.canUndo)
        XCTAssertEqual(workspace.composition, fresh)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testSeekClipsHeldNotesAndPreservesMusicalPositionAcrossTempoChanges() throws {
        var song = MIDIComposition(bpm: 120, bars: 4, notes: [
            MIDINote(pitch: 57, startTick: 0, durationTicks: 480),
            MIDINote(pitch: 60, startTick: 1440, durationTicks: 960),
            MIDINote(pitch: 72, startTick: 2880, durationTicks: 480)
        ])
        let (engine, sequence, _) = try MIDITransport.makeGraph(song, start: 1920)
        defer { engine.stop() }
        let track = try XCTUnwrap(sequence.tracks.first)
        XCTAssertEqual(track.lengthInBeats, 12, accuracy: 0.001)
        var starts = [Double]()
        var lengths = [Double]()
        track.enumerateEvents(in: AVMakeBeatRange(0, 12)) { event, time, _ in
            if let note = event as? AVMIDINoteEvent {
                starts.append(time.pointee)
                lengths.append(note.duration)
            }
        }
        XCTAssertEqual(starts, [0, 2])
        XCTAssertEqual(lengths, [1, 1])
        let transport = MIDITransport()
        transport.seek(to: 1920, in: song)
        XCTAssertEqual(transport.position, 2, accuracy: 0.001)
        let before = song
        song.bpm = 60
        try transport.synchronize(from: before, to: song)
        XCTAssertEqual(transport.position, 4, accuracy: 0.001)
        try transport.play(song)
        transport.pause()
        XCTAssertFalse(transport.isPlaying)
        XCTAssertGreaterThanOrEqual(transport.tick(bpm: song.bpm), 1920)
        let paused = transport.position
        try transport.play(song)
        XCTAssertEqual(transport.position, paused, accuracy: 0.002)
        transport.stop()
        XCTAssertEqual(transport.position, 0)
    }

    @MainActor
    func testSilentRecordingClockStartsAtCursor() throws {
        let song = MIDIComposition()
        let transport = MIDITransport()
        transport.seek(to: 3840, in: song)
        try transport.play(song)
        defer { transport.stop() }
        let start = transport.tick(bpm: song.bpm)
        XCTAssertGreaterThanOrEqual(start, 3840)
        var take = MIDITake(bars: song.bars)
        take.receive(.press(64, 96), at: start)
        XCTAssertEqual(take.snapshot(at: start + 120).first?.startTick, start)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testRecoveryReconnectsOriginalUnlessFileChangedOrMoved() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Song.resona")
        let draft = directory.appendingPathComponent("Recovery.json")
        let session = MIDIProjectSession()
        var song = MIDIComposition(bpm: 97, notes: [MIDINote(pitch: 60, startTick: 240)])
        try session.write(song, to: file, replacing: true)
        song.bpm = 109
        try session.checkpoint(song, at: draft)
        let restored = MIDIProjectSession()
        XCTAssertEqual(try restored.recover(from: draft), song)
        XCTAssertEqual(restored.title, "Song")
        XCTAssertEqual(restored.saved?.bpm, 97)
        XCTAssertTrue(restored.hasChanges(song))
        XCTAssertFalse(restored.recoveredWithoutFile)
        try MIDIProject(MIDIComposition(bpm: 133)).data().write(to: file)
        XCTAssertEqual(try restored.recover(from: draft), song)
        XCTAssertTrue(restored.recoveredWithoutFile)
        XCTAssertNil(restored.url)
        XCTAssertThrowsError(try restored.write(song, to: file, replacing: false))
        XCTAssertEqual(try MIDIProject.read(Data(contentsOf: file)).composition.bpm, 133)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(try restored.recover(from: draft), song)
        XCTAssertNil(restored.url)
        XCTAssertTrue(restored.recoveredWithoutFile)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testNotePreviewChangesInstrumentAndReleasesOnlyCurrentVoice() async throws {
        let preview = MIDINotePreview()
        defer { preview.close() }
        let chord = [60, 64, 67, 60].map { MIDINote(pitch: $0, startTick: 0) }
        try preview.play(chord, on: MIDITrack())
        XCTAssertEqual(preview.pitches, [60, 64, 67])
        try preview.play([chord[1]], on: MIDITrack(program: 24), held: true)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(preview.pitches, [64])
        preview.stop()
        XCTAssertTrue(preview.pitches.isEmpty)
        try preview.play([chord[2]], on: MIDITrack(program: 24))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(preview.pitches.isEmpty)
    }
}

extension MIDICompositionTests {
    func testVelocityStrokeInterpolatesAcrossNotesAndRespectsSelection() throws {
        var track = MIDITrack(notes: [0, 240, 240, 480, 720].enumerated().map {
            MIDINote(pitch: 60 + $0.offset, startTick: $0.element)
        })
        let low = VelocityPoint(tick: 0, velocity: -40)
        let high = VelocityPoint(tick: 480, velocity: 200)
        track.drawVelocity(from: high, to: low, tolerance: 0, selection: nil)
        XCTAssertEqual(track.notes.map(\.velocity), [1, 64, 64, 127, 96])
        let point = VelocityPoint(tick: 242, velocity: 100)
        track.drawVelocity(from: point, to: point, tolerance: 4, selection: [track.notes[2].id])
        XCTAssertEqual(track.notes.map(\.velocity), [1, 64, 100, 127, 96])
        let song = MIDIComposition(notes: track.notes)
        let restored = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(restored.notes.sorted { $0.pitch < $1.pitch }.map(\.velocity), [1, 64, 100, 127, 96])
    }
}

extension MIDICompositionTests {
    func testRulerSnapsBothDirectionsAndKeepsSharedEdgesInTheIntendedRegion() throws {
        let track = MIDITrack(regionLayout: [MIDIRegion(start: 0, bars: 1), MIDIRegion(start: 1, bars: 1)])
        XCTAssertEqual(track.snappedSelection(from: 0.44, to: 8.11, step: 120)?.ticks, 0..<960)
        XCTAssertEqual(track.snappedSelection(from: 8.11, to: 0.44, step: 120)?.ticks, 0..<960)
        XCTAssertEqual(track.snappedSelection(from: 16, to: 8, step: 120)?.ticks, 960..<1920)
        XCTAssertEqual(track.snappedSelection(from: 16, to: 20, step: 120)?.ticks, 1920..<2400)
        XCTAssertEqual(track.snappedSelection(from: 12, to: 24, step: 120)?.ticks, 1440..<1920)
        XCTAssertEqual(track.snappedSelection(from: 0.1, to: 2.9, step: 160)?.ticks, 0..<480)
        XCTAssertEqual(track.snappedSelection(from: 4.1, to: 4.3, step: 30)?.ticks, 120..<150)
        XCTAssertNil(track.snappedSelection(from: 40, to: 45, step: 120))
    }
}

extension MIDICompositionTests {
    @MainActor
    func testCountInProtectsStartAndCancelsAtCursor() throws {
        let song = MIDIComposition(bpm: 120, bars: 8)
        let transport = MIDITransport()
        transport.seek(to: 1920, in: song)
        try transport.play(song, metronome: true, countIn: 4)
        XCTAssertEqual(transport.remainingBeats, 4)
        XCTAssertNil(transport.captureTick(bpm: song.bpm))
        transport.setMetronome(false)
        XCTAssertTrue(transport.isPlaying)
        transport.pause()
        XCTAssertEqual(transport.tick(bpm: song.bpm), 1920)
        XCTAssertEqual(transport.remainingBeats, 0)
    }

    func testClickAndLeadInShareTimelineButStayOutOfExports() throws {
        let song = MIDIComposition(bpm: 120, bars: 2, notes: [
            MIDINote(pitch: 60, startTick: 0), MIDINote(pitch: 72, startTick: 1920)
        ])
        let (engine, sequence, _) = try MIDITransport.makeGraph(song, start: 480, leadInBeats: 4)
        defer { engine.stop() }
        let click = try MIDITransport.addClick(to: sequence, engine: engine, range: 480..<3840,
                                               loop: false, countIn: 4)
        XCTAssertEqual(sequence.tracks.count, 2)
        var starts: [Double] = []
        sequence.tracks[0].enumerateEvents(in: AVMakeBeatRange(0, 12)) { event, time, _ in
            if event is AVMIDINoteEvent { starts.append(time.pointee) }
        }
        XCTAssertEqual(starts, [3, 7])
        var strong: [Double] = []
        var all: [Double] = []
        click.enumerateEvents(in: AVMakeBeatRange(0, 12)) { event, time, _ in
            guard let note = event as? AVMIDINoteEvent else { return }
            if note.key == 76 { strong.append(time.pointee) }
            all.append(time.pointee)
        }
        XCTAssertEqual(strong, [3, 7])
        XCTAssertEqual(all, (0...10).map(Double.init))
        let exported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(exported.tracks.count, 1)
        XCTAssertEqual(exported.notes.map(\.pitch), [60, 72])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        var silent = song
        silent.current.muted = true
        try MIDITransport.renderWAV(silent, to: url)
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        let peak = (0..<Int(buffer.frameLength)).reduce(Float(0)) { max($0, abs(samples[$1])) }
        XCTAssertLessThan(peak, 0.0001)
    }

    @MainActor
    func testCountingEndsAndCaptureUsesOriginalTimeline() async throws {
        let song = MIDIComposition(bpm: 240, bars: 4)
        let transport = MIDITransport()
        transport.seek(to: 3840, in: song)
        try transport.play(song, metronome: false, countIn: 1)
        defer { transport.stop() }
        XCTAssertNil(transport.captureTick(bpm: song.bpm))
        try await Task.sleep(for: .milliseconds(450))
        transport.update()
        XCTAssertEqual(transport.remainingBeats, 0)
        let tick = try XCTUnwrap(transport.captureTick(bpm: song.bpm))
        XCTAssertGreaterThanOrEqual(tick, 3840)
        XCTAssertLessThan(tick, 4800)
    }
}

extension MIDICompositionTests {
    func testLibraryProgramsAndVariationsRoundTrip() throws {
        let voices = MIDIInstrument.catalog
        XCTAssertEqual(Set(voices.map(\.id)).count, voices.count)
        XCTAssertEqual(voices.filter { !$0.drums && $0.bank == 0 }.count, 128)
        let variation = try XCTUnwrap(voices.first { $0.bank == 8 })
        let kit = try XCTUnwrap(voices.first { $0.drums && $0.program == 32 })
        var song = MIDIComposition(notes: [MIDINote(pitch: 48, startTick: 0)])
        variation.apply(to: &song.current)
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 38, startTick: 0)]))
        kit.apply(to: &song.tracks[1])
        let restored = try MIDIProject.read(MIDIProject(song).data()).composition
        XCTAssertEqual(restored.tracks.map(\.voice), [variation, kit])
        let midi = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(midi.tracks.map(\.voice), [variation, kit])
        let range = try XCTUnwrap(song.excerpt(in: 0..<480))
        XCTAssertEqual(range.current.voice, variation)
    }

    func testLibraryLoadsEveryReportedInstrument() throws {
        let sampler = AVAudioUnitSampler()
        for voice in MIDIInstrument.catalog {
            try sampler.loadSoundBankInstrument(at: MIDIInstrument.soundBank, program: voice.program,
                                                 bankMSB: voice.drums ? 120 : 121, bankLSB: voice.bank)
        }
    }
}

extension MIDICompositionTests {
    @MainActor
    func testPasteAcrossTracksPreservesTimingAndUndoesGrowth() throws {
        let a = MIDINote(pitch: 67, startTick: 120, durationTicks: 83, velocity: 101)
        let b = MIDINote(pitch: 72, startTick: 346, durationTicks: 221, velocity: 52)
        var song = MIDIComposition(bars: 1, notes: [a, b, MIDINote(pitch: 65, startTick: 200)])
        let phrase = try XCTUnwrap(MIDIPhrase(song.current, ids: [a.id, b.id], time: nil))
        song.tracks.append(MIDITrack(program: 24))
        song.active = 1
        let workspace = MIDIWorkspace(song)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        let ids = try XCTUnwrap(workspace.composition.paste(phrase, at: 1800))
        manager.endUndoGrouping()
        let pasted = workspace.composition
        XCTAssertEqual(pasted.bars, 2)
        XCTAssertEqual(pasted.notes.map(\.startTick), [1800, 2026])
        XCTAssertEqual(pasted.notes.map(\.pitch), [67, 72])
        XCTAssertEqual(pasted.notes.map(\.durationTicks), [83, 221])
        XCTAssertEqual(pasted.notes.map(\.velocity), [101, 52])
        XCTAssertEqual(pasted.current.program, 24)
        XCTAssertEqual(pasted.tracks[0], song.tracks[0])
        XCTAssertTrue(ids.isDisjoint(with: [a.id, b.id]))
        manager.undo()
        XCTAssertEqual(workspace.composition, song)
        manager.redo()
        XCTAssertEqual(workspace.composition, pasted)
    }

    func testTimeCutSplitsSustainedNotesAndRepeatPreservesRests() throws {
        var song = MIDIComposition(notes: [MIDINote(pitch: 60, startTick: 0, durationTicks: 1200)])
        let cut = try XCTUnwrap(MIDIPhrase(song.current, ids: [], time: 300..<900))
        song.cut(cut)
        XCTAssertEqual(song.notes.map(\.startTick), [0, 900])
        XCTAssertEqual(song.notes.map(\.durationTicks), [300, 300])
        XCTAssertEqual(cut.notes.first?.durationTicks, 600)
        let phrase = try XCTUnwrap(MIDIPhrase(song.current, ids: [], time: 480..<1440))
        let ids = try XCTUnwrap(song.paste(phrase, at: 1440))
        let next = try XCTUnwrap(MIDIPhrase(song.current, ids: ids, time: nil, span: 1440..<2400))
        XCTAssertNotNil(song.paste(next, at: next.range.upperBound))
        XCTAssertEqual(song.notes.map(\.startTick), [0, 900, 1860, 2820])
        let saved = try MIDIProject(song).data()
        XCTAssertNil(song.paste(phrase, at: 1024 * 1920 - 959))
        XCTAssertEqual(song, try MIDIProject.read(saved).composition)
    }
}

extension MIDICompositionTests {
    func testTranspositionPreservesIntervalsOrRejectsWholeSelection() {
        var song = MIDIComposition(notes: [60, 64, 67, 116].map { MIDINote(pitch: $0, startTick: 120) })
        let chord = Set(song.notes.prefix(3).map(\.id))
        XCTAssertTrue(song.transpose(chord, by: -12))
        XCTAssertTrue(song.transpose(chord, by: 1))
        XCTAssertEqual(song.notes.map(\.pitch), [49, 53, 56, 116])
        let original = song
        XCTAssertFalse(song.transpose(Set(song.notes.map(\.id)), by: 12))
        XCTAssertFalse(song.transpose(chord, by: -50))
        XCTAssertEqual(song, original)
    }
}

extension MIDICompositionTests {
    func testNamedTracksRetainOrderAndSelectionAcrossProjectAndMIDI() throws {
        var song = MIDIComposition(notes: [MIDINote(pitch: 50, startTick: 0)])
        song.current.rename("  왼손  ")
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 73, startTick: 240)]))
        let title = String(repeating: "멜로디", count: 18)
        song.tracks[1].rename(title)
        let id = song.current.id
        song.moveTrack(1, to: 0)
        XCTAssertEqual(song.active, 1)
        XCTAssertEqual(song.current.id, id)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        let imported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(imported.tracks.map(\.title), [title, "왼손"])
        let section = try XCTUnwrap(song.excerpt(in: 0..<480))
        XCTAssertEqual(try MIDIComposition.readMIDI(section.midiData()).current.title, "왼손")
        song.current.rename("  ")
        XCTAssertEqual(song.current.title, song.current.instrument)
    }
}

extension MIDICompositionTests {
    func testArrangementZoomAnchorsMusicalTimeAndMapsSelectionAfterScrolling() {
        let fit = ArrangementViewport(bars: 1024, width: 960)
        XCTAssertEqual(fit.visible, 0..<1024)
        let zoomed = fit.zoomed(to: 0.75, at: 720)
        XCTAssertEqual(zoomed.position(720), 768, accuracy: 0.000001)
        XCTAssertEqual(zoomed.span, 2, accuracy: 0.000001)
        XCTAssertEqual(zoomed.bar(at: 719), 767)
        XCTAssertEqual(zoomed.bar(at: 720), 768)
        XCTAssertEqual(zoomed.beatTick(at: 840), 768 * 1920 + 480)
        XCTAssertEqual(zoomed.x(768.25), 840, accuracy: 0.000001)
        let last = zoomed.scrolled(to: 1024)
        XCTAssertEqual(last.visible, 1022..<1024)
        XCTAssertEqual(last.beatTick(at: 960), 1024 * 1920 - 480)
        XCTAssertEqual(last.zoomed(to: 0, at: 230), fit)
        XCTAssertEqual(last.scrolled(to: -20).start, 0)
    }

    func testArrangementFollowAndBoundsAtDifferentSongLengths() {
        for bars in [1, 3, 16, 99, 1024] {
            let view = ArrangementViewport(bars: bars, width: 820, zoom: 1)
            XCTAssertEqual(view.span, 0.25, accuracy: 0.000001)
            XCTAssertEqual(view.following(0.2), view)
            let last = view.following(Double(bars) - 0.01)
            XCTAssertEqual(last.visible, (bars - 1)..<bars)
            XCTAssertEqual(last.end, Double(bars), accuracy: 0.000001)
            XCTAssertEqual(last.following(0).start, 0)
            XCTAssertEqual(last.bar(at: 400), bars - 1)
            XCTAssertEqual(last.beatTick(at: 400), bars * 1920 - 480)
        }
    }
}

extension MIDICompositionTests {
    func testArrangementFitHandlesUnevenLengthsAndShortSelections() {
        let view = ArrangementViewport(bars: 77, width: 832)
        let bars = view.fitting((21 * 1920)..<(28 * 1920))
        XCTAssertEqual(bars.visible, 21..<28)
        XCTAssertEqual(bars.x(21), 0, accuracy: 0.000001)
        XCTAssertEqual(bars.x(28), 832, accuracy: 0.000001)
        let short = view.fitting(1900..<1940)
        XCTAssertEqual(short.span, 0.25, accuracy: 0.000001)
        XCTAssertEqual(short.x(1), 416, accuracy: 0.000001)
        XCTAssertEqual(view.fitting(0..<1).start, 0)
        XCTAssertEqual(view.fitting(0..<(77 * 1920)), view)
    }
}

extension MIDICompositionTests {
    func testLegacyRegionsDecodeAndTickRegionsSurviveProjectAndTrackDuplication() throws {
        let id = UUID()
        let legacy = Data("{\"id\":\"\(id)\",\"start\":2,\"bars\":3}".utf8)
        let region = try JSONDecoder().decode(MIDIRegion.self, from: legacy)
        XCTAssertEqual(region.ticks, 3840..<9600)
        let invalid = Data("{\"id\":\"\(id)\",\"startTick\":1,\"durationTicks\":\(Int.max)}".utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(MIDIRegion.self, from: invalid))
        var song = MIDIComposition(bars: 8, notes: [MIDINote(pitch: 64, startTick: 4000)])
        song.current.regionLayout = [region]
        song.current.resizeRegionStart(id, to: 3993)
        song.current.resizeRegion(id, durationTicks: 630, limit: 8)
        song.duplicateTrack(0)
        XCTAssertNotEqual(song.current.regions.first?.id, id)
        XCTAssertEqual(song.current.regions.first?.ticks, 3993..<4623)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testTickSplitTransferResizeAndExactMIDIExport() throws {
        var song = MIDIComposition(bars: 3, notes: [
            MIDINote(pitch: 59, startTick: 123, durationTicks: 720, velocity: 71)
        ])
        let right = try XCTUnwrap(song.current.splitRegion(atTick: 480))
        XCTAssertEqual(song.current.regions.map(\.ticks), [0..<480, 480..<1920])
        XCTAssertEqual(song.notes.map(\.durationTicks), [357, 363])
        song.current.resizeRegion(right, durationTicks: 20, limit: 3)
        XCTAssertEqual(song.current.regions.last?.ticks, 480..<843)
        song.current.resizeRegion(right, durationTicks: 600, limit: 3)
        XCTAssertNil(song.current.placeRegion(right, atTick: 479, copy: false, limit: 3))
        XCTAssertEqual(song.current.placeRegion(right, atTick: 600, copy: false, limit: 3), right)
        song.current.resizeRegionStart(right, to: 800)
        XCTAssertEqual(song.current.regions.last?.ticks, 600..<1200)
        song.current.resizeRegionStart(right, to: 200)
        XCTAssertEqual(song.current.regions.last?.ticks, 480..<1200)
        XCTAssertEqual(song.notes.map(\.startTick), [123, 600])
        let source = try XCTUnwrap(song.current.regions.last)
        song.tracks.append(MIDITrack(program: 40))
        XCTAssertNotNil(song.transfer(source, from: 0, to: 1, atTick: 1973, copy: true))
        let copy = try XCTUnwrap(song.current.regions.first)
        XCTAssertEqual(copy.ticks, 1973..<2693)
        XCTAssertEqual(song.notes.first?.startTick, 2093)
        XCTAssertNotEqual(song.notes.first?.id, song.tracks[0].notes.last?.id)
        let section = try XCTUnwrap(song.excerpt(in: copy.ticks))
        let data = section.midiData(endTick: copy.durationTicks)
        let seq = AVAudioSequencer(audioEngine: AVAudioEngine())
        try seq.load(from: data, options: [])
        XCTAssertEqual(seq.tracks[0].lengthInBeats, 1.5, accuracy: 0.001)
        let imported = try MIDIComposition.readMIDI(data)
        XCTAssertEqual(imported.notes.first?.startTick, 120)
        XCTAssertEqual(imported.notes.first?.durationTicks, 363)
        XCTAssertEqual(imported.notes.first?.velocity, 71)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testSubBarGapAndRelativeSnapping() throws {
        var song = MIDIComposition(bars: 1)
        song.current.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 480),
                                     MIDIRegion(startTick: 960, durationTicks: 960)]
        song.notes = [MIDINote(pitch: 62, startTick: 600, durationTicks: 120)]
        XCTAssertEqual(song.current.regions.map(\.ticks), [0..<480, 480..<960, 960..<1920])
        _ = try MIDIProject(song).data()
        let view = ArrangementViewport(bars: 1, width: 384)
        let step = ArrangementSnap.smart.step(barWidth: view.barWidth, division: 160)
        XCTAssertEqual(step, 120)
        XCTAssertEqual(view.tickDelta(25, step: step), 120)
        XCTAssertEqual(view.tickDelta(-25, step: step), -120)
        XCTAssertEqual(ArrangementSnap.division.step(barWidth: 35, division: 160), 160)
        XCTAssertEqual(view.snappedTick(at: 90, step: 160), 320)
    }
}

extension MIDICompositionTests {
    func testSnappedArrangementRangeAndPlaceholderCreation() throws {
        let view = ArrangementViewport(bars: 2, width: 384)
        let range = view.selection(from: 51, to: 117, step: 120)
        XCTAssertEqual(range, 480..<1200)
        XCTAssertEqual(view.selection(from: 117, to: 51, step: 120), range)
        XCTAssertEqual(view.selection(from: -14, to: 405, step: 120), 0..<3840)
        var track = MIDITrack()
        let id = try XCTUnwrap(track.createRegion(ticks: range, limit: 2))
        XCTAssertEqual(track.regions.map(\.ticks), [range])
        XCTAssertNil(track.createRegion(ticks: 1100..<1400, limit: 2))
        XCTAssertNotNil(track.createRegion(ticks: 1200..<1320, limit: 2))
        XCTAssertEqual(track.regions.first?.id, id)
        XCTAssertNil(track.isolateRegion(600..<1320))
    }

    @MainActor
    func testSplitAtSelectionBordersSplitsHeldNotesAndUndoesAsOneEdit() throws {
        let song = MIDIComposition(notes: [MIDINote(pitch: 62, startTick: 120, durationTicks: 1440, velocity: 83)])
        let workspace = MIDIWorkspace(song)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        let selected = workspace.composition.current.isolateRegion(480..<1200)
        manager.endUndoGrouping()
        let part = workspace.composition.current
        XCTAssertEqual(part.regions.map(\.ticks), [0..<480, 480..<1200, 1200..<1920])
        XCTAssertEqual(part.regions[1].id, selected)
        XCTAssertEqual(part.notes.map(\.startTick), [120, 480, 1200])
        XCTAssertEqual(part.notes.map(\.durationTicks), [360, 720, 360])
        XCTAssertEqual(part.notes.map(\.velocity), [83, 83, 83])
        _ = try MIDIProject(workspace.composition).data()
        manager.undo()
        XCTAssertEqual(workspace.composition, song)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testRegionGroupVacatesSlotsAtomicallyAndRestoresInOneUndo() throws {
        var song = MIDIComposition(bars: 4)
        let blocks = [0, 480, 1560].map { MIDIRegion(startTick: $0, durationTicks: 480) }
        song.current.regionLayout = blocks
        song.notes = blocks.map { MIDINote(pitch: 67, startTick: $0.startTick + 11, durationTicks: 120) }
        let keys = Set(blocks.prefix(2).map { RegionKey(track: song.current.id, region: $0.id) })
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: keys))
        XCTAssertNil(song.placeGroup(group, delta: 480, rows: 0, copy: true))
        let original = song
        XCTAssertNil(song.placeGroup(group, delta: 601, rows: 0, copy: false))
        XCTAssertEqual(song, original)
        let workspace = MIDIWorkspace(song)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        XCTAssertEqual(workspace.composition.placeGroup(group, delta: 480, rows: 0, copy: false), keys)
        manager.endUndoGrouping()
        let result = workspace.composition
        XCTAssertEqual(result.current.regions.map(\.startTick), [480, 960, 1560])
        XCTAssertEqual(result.notes.map(\.startTick), [491, 971, 1571])
        XCTAssertEqual(result.notes.map(\.id), original.notes.map(\.id))
        manager.undo()
        XCTAssertEqual(workspace.composition, original)
        manager.redo()
        XCTAssertEqual(workspace.composition, result)
    }

    func testMultitrackRegionMoveCopyDeleteAndMIDISelection() throws {
        var song = MIDIComposition(bpm: 93, bars: 6)
        song.tracks = (0..<2).map { index in
            let start = index * 240 + 120
            return MIDITrack(notes: [
                MIDINote(pitch: 54 + index, startTick: start + 30, durationTicks: 90, velocity: 71),
                MIDINote(pitch: 88, startTick: 2000)
            ], regionLayout: [MIDIRegion(startTick: start, durationTicks: 480),
                              MIDIRegion(startTick: 1920, durationTicks: 960)], program: UInt8(index * 24))
        }
        let keys = Set(song.tracks.map { RegionKey(track: $0.id, region: $0.regions[0].id) })
        song.tracks.append(MIDITrack(program: 40))
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: keys))
        XCTAssertEqual(group.ticks, 120..<840)
        let section = try XCTUnwrap(group.excerpt(in: song))
        let midi = section.midiData(endTick: group.ticks.count)
        let imported = try MIDIComposition.readMIDI(midi)
        XCTAssertEqual(imported.tracks.map(\.program), [0, 24])
        XCTAssertEqual(imported.tracks.flatMap(\.notes).map(\.pitch), [54, 55])
        XCTAssertEqual(imported.tracks.flatMap(\.notes).map(\.startTick), [30, 270])
        let original = song
        XCTAssertNil(song.placeGroup(group, delta: 0, rows: 2, copy: false))
        XCTAssertNil(song.placeGroup(group, delta: 1400, rows: 0, copy: false))
        XCTAssertEqual(song, original)
        let moved = try XCTUnwrap(song.placeGroup(group, delta: 0, rows: 1, copy: false))
        XCTAssertEqual(song.tracks.map(\.program), [0, 24, 40])
        XCTAssertEqual(song.tracks.map { $0.notes.map(\.pitch) }, [[88], [54, 88], [55]])
        XCTAssertEqual(song.tracks[1].notes[0].id, original.tracks[0].notes[0].id)
        let next = try XCTUnwrap(MIDIRegionGroup(song, selection: moved))
        let copies = try XCTUnwrap(song.placeGroup(next, delta: 3000, rows: 0, copy: true))
        XCTAssertTrue(copies.isDisjoint(with: moved))
        XCTAssertEqual(song.tracks[2].notes.map(\.startTick), [390, 3390])
        XCTAssertNotEqual(song.tracks[2].notes[0].id, song.tracks[2].notes[1].id)
        song.removeRegions(moved)
        XCTAssertEqual(song.tracks[2].notes.map(\.startTick), [3390])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testLinkedLoopFollowsSourceAndClipsPlaybackSeekAndExport() throws {
        var song = MIDIComposition(bars: 4, notes: [
            MIDINote(pitch: 55, startTick: 120, durationTicks: 300, velocity: 81)
        ])
        let source = MIDIRegion(startTick: 0, durationTicks: 480)
        song.current.regionLayout = [source]
        song.current.setLoop(source.id, until: 1230, limit: song.bars)
        song.notes[0].pitch = 67
        let events = song.current.playbackNotes
        XCTAssertEqual(song.notes.count, 1)
        XCTAssertEqual(events.map(\.pitch), [67, 67, 67])
        XCTAssertEqual(events.map(\.startTick), [120, 600, 1080])
        XCTAssertEqual(events.map(\.durationTicks), [300, 300, 150])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        let imported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(imported.notes.map(\.startTick), [120, 600, 1080])
        XCTAssertEqual(imported.notes.map(\.durationTicks), [300, 300, 150])
        let (engine, sequencer, _) = try MIDITransport.makeGraph(song, start: 720)
        defer { engine.stop() }
        var starts: [Int] = []
        var lengths: [Int] = []
        sequencer.tracks[0].enumerateEvents(in: AVMakeBeatRange(0, 16)) { event, time, _ in
            guard let note = event as? AVMIDINoteEvent else { return }
            starts.append(Int((time.pointee * 480).rounded()))
            lengths.append(Int((note.duration * 480).rounded()))
        }
        XCTAssertEqual(starts, [0, 360])
        XCTAssertEqual(lengths, [180, 150])
        let key = RegionKey(track: song.current.id, region: source.id)
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: [key]))
        let excerpt = try XCTUnwrap(group.excerpt(in: song))
        XCTAssertEqual(excerpt.notes.map(\.startTick), [120, 600, 1080])
        _ = try MIDIProject(excerpt).data()
        song.toggleLoops([key])
        XCTAssertEqual(song.current.regions, [source])
        XCTAssertEqual(song.current.playbackNotes, song.notes)
    }

    func testLoopStopsAtNextRegionAndMaterializesOnSplitOrOverdub() throws {
        let region = MIDIRegion(startTick: 120, durationTicks: 480)
        let next = MIDIRegion(startTick: 1560, durationTicks: 240)
        var track = MIDITrack(notes: [MIDINote(pitch: 61, startTick: 180, durationTicks: 120)],
                              regionLayout: [region, next])
        track.setLoop(region.id, until: 9999, limit: 4)
        XCTAssertEqual(track.regions.first?.endTick, 1560)
        XCTAssertEqual(track.loopNotes().map(\.startTick), [660, 1140])
        var split = track
        XCTAssertNotNil(split.splitRegion(atTick: 720))
        XCTAssertEqual(split.notes.map(\.startTick), [180, 660, 720, 1140])
        XCTAssertEqual(split.notes.map(\.durationTicks), [120, 60, 60, 120])
        XCTAssertTrue(split.loopedRegions.isEmpty)
        track.notes.append(MIDINote(pitch: 72, startTick: 1100, durationTicks: 120))
        XCTAssertTrue(track.loopedRegions.isEmpty)
        XCTAssertEqual(track.notes.map(\.startTick), [180, 660, 1100, 1140])
        XCTAssertEqual(Set(track.notes.map(\.id)).count, 4)
    }

    func testTimeCutInsideLoopPreservesOtherIterationsAndCopyStaysLinked() throws {
        var song = MIDIComposition(bars: 6, notes: [MIDINote(pitch: 65, startTick: 0, durationTicks: 240)])
        let id = song.current.id
        song.current.setLoop(id, until: 5760, limit: 6)
        let other = try XCTUnwrap(song.current.placeRegion(id, atTick: 5760, copy: true, limit: 6))
        XCTAssertEqual(song.current.loopedRegions.count, 2)
        let phrase = try XCTUnwrap(MIDIPhrase(song.current, ids: [], time: 1920..<2400))
        song.cut(phrase)
        XCTAssertEqual(song.current.loopedRegions.map(\.id), [other])
        XCTAssertEqual(song.current.playbackNotes.map(\.startTick), [0, 3840, 5760, 7680, 9600])
        _ = try MIDIProject(song).data()
    }
}

extension MIDICompositionTests {
    func testRegionMarqueeUsesScrolledTimeAndLaneBoundsInEitherDirection() {
        var song = MIDIComposition(bars: 16)
        song.tracks = (0..<3).map { _ in
            MIDITrack(regionLayout: [MIDIRegion(start: 2, bars: 1), MIDIRegion(start: 3, bars: 1)])
        }
        let view = ArrangementViewport(bars: 16, width: 800, zoom: 0.5, start: 2)
        let expected = Set(song.tracks.prefix(2).map { RegionKey(track: $0.id, region: $0.regions[0].id) })
        let down = RegionMarquee(from: CGPoint(x: 10, y: 3), to: CGPoint(x: 399, y: 157),
                                 track: 0, height: 76, view: view, song: song, initial: [])
        XCTAssertEqual(down.selection, expected)
        let extra = RegionKey(track: song.tracks[2].id, region: song.tracks[2].regions[1].id)
        let up = RegionMarquee(from: CGPoint(x: 399, y: 5), to: CGPoint(x: 10, y: -149),
                               track: 2, height: 76, view: view, song: song, initial: [extra])
        XCTAssertEqual(up.selection, expected.union([extra]))
    }
}

extension MIDICompositionTests {
    private func writeStem(rate: Double = 44100, frequency: Double = 440) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = UInt32(rate / 2)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData)
        for i in 0..<Int(frames) {
            samples[0][i] = Float(sin(Double(i) * 2 * .pi * frequency / rate)) * 0.4
            samples[1][i] = samples[0][i]
        }
        try file.write(from: buffer)
        return url
    }

    private func bounceSamples(_ song: MIDIComposition) throws -> [Float] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try MIDITransport.renderWAV(song, to: url)
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: try XCTUnwrap(buffer.floatChannelData)[0], count: Int(buffer.frameLength)))
    }

    func testBounceFrameCountRoundsSharedCutsAndOnlyAddsReleaseForFullProject() throws {
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.tempoEvents = [.init(tick: 480, bpm: 60)]
        let first = try MIDITransport.bounceFrameCount(song, range: 0..<360, tail: false)
        let middle = try MIDITransport.bounceFrameCount(song, range: 360..<840, tail: false)
        let last = try MIDITransport.bounceFrameCount(song, range: 840..<1920, tail: true)
        XCTAssertEqual(first, 16538)
        XCTAssertEqual(middle, 55125 - 16538)
        XCTAssertEqual(first + middle + last, 154350)
        XCTAssertEqual(try MIDITransport.bounceFrameCount(song, range: nil, tail: false), 154350)
        XCTAssertEqual(try MIDITransport.bounceFrameCount(song, range: nil, tail: true), 198450)
        XCTAssertEqual(try MIDITransport.bounceFrameCount(song, range: 0..<1920, tail: true), 198450)
    }

    func testFloatSelectionBounceKeepsHeldNoteAcrossTempoChangeWithoutTail() throws {
        var song = MIDIComposition(bpm: 120, bars: 1, notes: [
            .init(pitch: 60, startTick: 120, durationTicks: 960, velocity: 110)
        ])
        song.tempoEvents = [.init(tick: 480, bpm: 60)]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try MIDITransport.renderWAV(song, to: url, range: 360..<840, tail: false, floatingPoint: true)
        let file = try AVAudioFile(forReading: url)
        let format = file.fileFormat.streamDescription.pointee
        XCTAssertEqual(format.mSampleRate, 44100)
        XCTAssertEqual(format.mChannelsPerFrame, 2)
        XCTAssertEqual(format.mBitsPerChannel, 32)
        XCTAssertNotEqual(format.mFormatFlags & kAudioFormatFlagIsFloat, 0)
        XCTAssertEqual(file.length, 38587)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        let peak = (0..<Int(buffer.frameLength)).map { abs(samples[$0]) }.max() ?? 0
        XCTAssertGreaterThan(peak, 0.001)
    }

    func testSelectionBounceMatchesFullStemPhaseAndEqualizerAtUnalignedCuts() throws {
        let source = try writeStem()
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: output)
        }
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.tempoEvents = [.init(tick: 240, bpm: 60)]
        try song.addStems([AudioStem.read(source, at: 0)])
        var eq = ChannelEQ()
        eq.bands[3].gain = -9
        song.outputEQ = eq
        let full = try bounceSamples(song)
        try MIDITransport.renderWAV(song, to: output, range: 181..<330)
        let file = try AVAudioFile(forReading: output)
        let format = file.fileFormat.streamDescription.pointee
        XCTAssertEqual(format.mBitsPerChannel, 24)
        XCTAssertEqual(format.mFormatFlags & kAudioFormatFlagIsFloat, 0)
        XCTAssertEqual(file.length, 19294 - 8315)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 10979))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        XCTAssertEqual(buffer.frameLength, 10979)
        let error = (0..<Int(buffer.frameLength)).map { abs(samples[$0] - full[8315 + $0]) }.max() ?? 1
        XCTAssertLessThan(error, 0.00001)
    }

    func testBounceSizeLimitUsesWrittenFramesAndSampleFormat() throws {
        let long = MIDIComposition(bpm: 12, bars: 1024)
        XCTAssertThrowsError(try MIDITransport.bounceFrameCount(long, range: nil, tail: false))
        let lastBeat = (long.endTick - 480)..<long.endTick
        XCTAssertEqual(try MIDITransport.bounceFrameCount(long, range: lastBeat, tail: false,
                                                           floatingPoint: true), 220_500)

        // This duration fits as 24-bit PCM but overflows RIFF as 32-bit float.
        let song = MIDIComposition(bpm: 16, bars: 1024)
        XCTAssertEqual(try MIDITransport.bounceFrameCount(song, range: nil, tail: false), 677_376_000)
        XCTAssertThrowsError(try MIDITransport.bounceFrameCount(song, range: nil, tail: false,
                                                              floatingPoint: true))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try MIDITransport.renderWAV(song, to: url, tail: false, floatingPoint: true)) {
            XCTAssertEqual($0 as? MIDIComposerError, .bounceTooLarge)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testInvalidBounceRangesFailBeforeCreatingOutput() {
        let song = MIDIComposition(bars: 1)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        for range in [-1..<480, 120..<120, 0..<1921, 1920..<2400] {
            XCTAssertThrowsError(try MIDITransport.bounceFrameCount(song, range: range, tail: false))
            XCTAssertThrowsError(try MIDITransport.renderWAV(song, to: url, range: range))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    func testCancelledBounceDoesNotCreateOutput() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let job = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try MIDITransport.renderWAV(MIDIComposition(bars: 1), to: url)
        }
        do {
            try await job.value
            XCTFail("Expected a cancelled render")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testVariableTempoWAVSchedulesMIDIOnsetAndRenderTail() throws {
        var song = MIDIComposition(bpm: 120, bars: 1, notes: [
            MIDINote(pitch: 60, startTick: 960, durationTicks: 480, velocity: 110)
        ])
        song.tempoEvents = [.init(tick: 480, bpm: 60), .init(tick: 1080, bpm: 120)]
        let audio = try bounceSamples(song)
        // 480 ticks at 120 BPM, 600 at 60, 840 at 120, plus the one-second release tail.
        XCTAssertEqual(Double(audio.count) / 44_100, 0.5 + 1.25 + 0.875 + 1, accuracy: 1.0 / 44_100)
        let onset = try XCTUnwrap(audio.firstIndex { abs($0) > 0.001 })
        // Allow for the instrument's attack, independently of the transport's tick conversion.
        XCTAssertEqual(Double(onset) / 44_100, 1.5, accuracy: 0.035)
    }

    @MainActor
    func testVariableTempoWAVPreservesStemLengthAcrossTempoChange() throws {
        let url = try writeStem()
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.tempoEvents = [.init(tick: 480, bpm: 60), .init(tick: 1080, bpm: 120)]
        try song.addStems([AudioStem.read(url, at: 960)])
        let audio = try bounceSamples(MIDIProject.read(MIDIProject(song).data()).composition)
        let first = try XCTUnwrap(audio.firstIndex { abs($0) > 0.001 })
        let last = try XCTUnwrap(audio.lastIndex { abs($0) > 0.001 })
        // A half-second sine wave starts at 1.5 s and passes through the change at 1.75 s.
        XCTAssertEqual(first, 66_151, accuracy: 2)
        XCTAssertEqual(last - first + 1, 22_049, accuracy: 2)
        XCTAssertEqual(Double(audio.count) / 44_100, 3.625, accuracy: 1.0 / 44_100)
    }

    @MainActor
    func testStemProjectRoundTripOffsetsAndMixedBounce() throws {
        let url = try writeStem()
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(bars: 1)
        let stem = try AudioStem.read(url, at: 480)
        XCTAssertGreaterThan(stem.peaks.max() ?? 0, 90)
        try song.addStems([stem])
        let restored = try MIDIProject.read(MIDIProject(song).data()).composition
        XCTAssertEqual(restored, song)
        let audio = try bounceSamples(restored)
        let first = try XCTUnwrap(audio.firstIndex { abs($0) > 0.001 })
        XCTAssertEqual(first, 22051, accuracy: 2)
        XCTAssertGreaterThan(audio[23000..<40000].map(abs).max() ?? 0, 0.35)
        XCTAssertLessThan(audio[45000...].map(abs).max() ?? 1, 0.0001)
        song.notes = [MIDINote(pitch: 60, startTick: 0, durationTicks: 240)]
        let mixed = try bounceSamples(song)
        XCTAssertGreaterThan(mixed[0..<18000].map(abs).max() ?? 0, 0.001)
        XCTAssertGreaterThan(mixed[23000..<40000].map(abs).max() ?? 0, 0.25)
        song.stems[0].solo = true
        XCTAssertTrue(song.audibleTracks.isEmpty)
        let solo = try bounceSamples(song)
        XCTAssertLessThan(solo[0..<20000].map(abs).max() ?? 1, 0.0001)
        song.stems[0].muted = true
        XCTAssertFalse(song.hasAudibleContent)
        XCTAssertLessThan(try bounceSamples(song).map(abs).max() ?? 1, 0.0001)
    }

    @MainActor
    func testStemSeekCountInCycleAndLiveMix() throws {
        let url = try writeStem(rate: 48000)
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(bars: 1)
        try song.addStems([AudioStem.read(url, at: 1800)])
        XCTAssertEqual(song.bars, 2)
        let engine = AVAudioEngine()
        let seek = try XCTUnwrap(StemPlayer.attach(to: engine, song: song, origin: 1920).first)
        XCTAssertEqual(seek.offset, 6000)
        XCTAssertEqual(seek.count, 18000)
        let lead = try XCTUnwrap(StemPlayer.attach(to: engine, song: song, origin: -480).first)
        XCTAssertEqual(lead.delay, 114000)
        let cycle = try XCTUnwrap(StemPlayer.attach(to: engine, song: song, cycle: 1680..<2040).first)
        XCTAssertEqual(cycle.delay, 6000)
        XCTAssertEqual(cycle.count, 12000)
        let transport = MIDITransport()
        try transport.play(song, cycle: 1680..<2040)
        defer { transport.stop() }
        var changed = song
        changed.stems[0].volume = 0.25
        changed.stems[0].pan = -0.2
        try transport.synchronize(from: song, to: changed)
        XCTAssertTrue(transport.isPlaying)
        let mixed = changed
        changed.stems[0].regions[0].startTick += 120
        try transport.synchronize(from: mixed, to: changed)
        XCTAssertTrue(transport.isPlaying)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testStemDiskSaveRecoveryAndRelinkPreservesMixAndTiming() throws {
        let source = try writeStem()
        let replacement = try writeStem(rate: 48000, frequency: 330)
        let project = source.deletingPathExtension().appendingPathExtension("resona")
        let recovery = source.deletingPathExtension().appendingPathExtension("json")
        defer {
            for url in [source, replacement, project, recovery] { try? FileManager.default.removeItem(at: url) }
        }
        var song = MIDIComposition(bars: 1)
        var stem = try AudioStem.read(source, at: 960)
        stem.pan = 0.35
        stem.volume = 0.6
        try song.addStems([stem])
        let session = MIDIProjectSession()
        XCTAssertTrue(session.hasChanges(song))
        try session.write(song, to: project, replacing: true)
        XCTAssertFalse(session.hasChanges(song))
        let opened = try MIDIProjectSession().open(project)
        XCTAssertEqual(opened, song)
        let output = try bounceSamples(opened)
        XCTAssertGreaterThan(output[44500..<60000].map(abs).max() ?? 0, 0.01)
        try session.checkpoint(song, at: recovery)
        let restored = try MIDIProjectSession().recover(from: recovery)
        XCTAssertEqual(restored, song)
        XCTAssertEqual(try restored.stems[0].open().length, 22050)
        try FileManager.default.removeItem(at: source)
        XCTAssertThrowsError(try restored.stems[0].open())
        try song.addStems([AudioStem.read(replacement, at: 0)], replacing: stem.id)
        XCTAssertTrue(session.hasChanges(song))
        XCTAssertEqual(song.stems.count, 1)
        XCTAssertEqual(song.stems[0].id, stem.id)
        XCTAssertEqual(song.stems[0].regions[0].startTick, 960)
        XCTAssertEqual(song.stems[0].volume, 0.6)
        XCTAssertEqual(song.stems[0].pan, 0.35)
        XCTAssertEqual(try song.stems[0].open().length, 24000)
        let relinked = try bounceSamples(song)
        XCTAssertGreaterThan(relinked[44500..<60000].map(abs).max() ?? 0, 0.01)
        XCTAssertLessThan(relinked[0..<43000].map(abs).max() ?? 1, 0.0001)
    }

    @MainActor
    func testStemBatchUndoAndRejectionOfOverflowingImports() throws {
        let url = try writeStem()
        defer { try? FileManager.default.removeItem(at: url) }
        let stem = try AudioStem.read(url, at: 1800)
        var other = try AudioStem.read(url, at: 1800)
        let original = MIDIComposition(bars: 1)
        let workspace = MIDIWorkspace(original)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        try workspace.composition.addStems([stem, other])
        manager.endUndoGrouping()
        XCTAssertEqual(workspace.composition.bars, 2)
        XCTAssertEqual(workspace.composition.stems.count, 2)
        manager.undo()
        XCTAssertEqual(workspace.composition, original)
        other.regions[0].startTick = 1024 * 1920 - 1
        XCTAssertThrowsError(try workspace.composition.addStems([stem, other]))
        XCTAssertEqual(workspace.composition, original)
        var invalid = original
        invalid.stems = [other]
        XCTAssertThrowsError(try MIDIProject(invalid).data())
    }
}

extension MIDICompositionTests {
    func testStemEdgeTrimsMatchSourceFramesAndBounceWithoutChangingFile() throws {
        let source = try writeStem()
        defer { try? FileManager.default.removeItem(at: source) }
        let bytes = try Data(contentsOf: source)
        let full = try AudioStem.read(source, at: 480)
        let scale = full.framesPerTick(120)
        let left = full.regions[0].edited(.left, by: 120, scale: scale, frames: full.frames, bars: 1, minimum: 120)
        XCTAssertEqual(left.startTick, 600)
        XCTAssertEqual(left.firstFrame, 5513)
        let both = left.edited(.right, by: -120, scale: scale, frames: full.frames, bars: 1, minimum: 120)
        XCTAssertEqual(both.duration(scale), 240)
        XCTAssertEqual(both.visibleFrames, 11025)
        var song = MIDIComposition(bars: 1)
        var trimmed = full
        trimmed.regions = [both]
        try song.addStems([trimmed])
        let saved = try MIDIProject.read(MIDIProject(song).data()).composition
        XCTAssertEqual(saved.stems[0], trimmed)
        let output = try bounceSamples(saved)
        let start = 27563
        XCTAssertLessThan(output[..<(start - 2)].map(abs).max() ?? 1, 0.0001)
        XCTAssertLessThan(output[(start + 11027)...].map(abs).max() ?? 1, 0.0001)
        XCTAssertGreaterThan(output[start..<(start + 11025)].map(abs).max() ?? 0, 0.35)
        let seek = try XCTUnwrap(StemPlayer.attach(to: AVAudioEngine(), song: song, origin: 720).first)
        // Tick 720 is frame 33075. The trimmed audio starts on frame 27563,
        // so seeking skips 5512 played samples, including the rounded half frame only once.
        let skipped: Int64 = 33075 - 27563
        XCTAssertEqual(seek.offset, both.firstFrame + skipped)
        XCTAssertEqual(Int64(seek.count), both.visibleFrames - skipped)
        try song.editAudio(both.id, .restore)
        XCTAssertEqual(song.stems[0], full)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testAudioCutsPreserveEveryRenderedSampleAcrossSourceRates() throws {
        for rate in [44100.0, 48000.0] {
            let url = try writeStem(rate: rate)
            defer { try? FileManager.default.removeItem(at: url) }
            let stem = try AudioStem.read(url, at: 133)
            var song = MIDIComposition(bpm: 121, bars: 1)
            try song.addStems([stem])
            let before = try bounceSamples(song)
            let middle = try XCTUnwrap(song.editAudio(stem.regions[0].id, .split(241)))
            let last = try XCTUnwrap(song.editAudio(middle, .split(418)))
            let parts = song.stems[0].regions
            XCTAssertEqual(parts.count, 3)
            XCTAssertEqual(parts[2].id, last)
            XCTAssertEqual(parts[0].duration(stem.framesPerTick(121)), 108)
            XCTAssertEqual(parts[1].duration(stem.framesPerTick(121)), 177)
            XCTAssertEqual(parts[0].endFrame, parts[1].firstFrame)
            XCTAssertEqual(parts[1].endFrame, parts[2].firstFrame)
            XCTAssertEqual(song.stems[0].playbackRegions(bpm: 121), stem.regions)
            let reopened = try MIDIProject.read(MIDIProject(song).data()).composition
            XCTAssertEqual(reopened, song)
            let after = try bounceSamples(reopened)
            XCTAssertEqual(before.count, after.count)
            XCTAssertEqual(zip(before, after).map { abs($0 - $1) }.max(), 0)
            try song.editAudio(middle, .delete)
            let gap = try bounceSamples(song)
            XCTAssertLessThan(gap[12000..<18000].map(abs).max() ?? 1, 0.0001)
            XCTAssertGreaterThan(gap[20000..<25000].map(abs).max() ?? 0, 0.25)
        }
    }

    @MainActor
    func testAudioRepeatUndoAndRelinkPreserveIndependentEdits() throws {
        let url = try writeStem()
        let other = try writeStem(rate: 48000)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: other)
        }
        let stem = try AudioStem.read(url, at: 1440)
        var song = MIDIComposition(bars: 1)
        try song.addStems([stem])
        let first = stem.regions[0].id
        let right = try XCTUnwrap(song.editAudio(first, .split(1680)))
        let workspace = MIDIWorkspace(song)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        let copy = try XCTUnwrap(workspace.composition.editAudio(first, .duplicate))
        manager.endUndoGrouping()
        XCTAssertEqual(workspace.composition.bars, 2)
        XCTAssertEqual(workspace.composition.stems[0].regions.map(\.startTick), [1440, 1680, 1920])
        manager.undo()
        XCTAssertEqual(workspace.composition, song)
        manager.redo()
        song = workspace.composition
        try song.addStems([AudioStem.read(other, at: 0)], replacing: stem.id)
        XCTAssertEqual(song.stems[0].regions.map(\.id), [first, right, copy])
        XCTAssertEqual(song.stems[0].regions.map(\.visibleFrames), [12000, 12000, 12000])
        song.stems[0].regions[2].id = right
        XCTAssertThrowsError(try MIDIProject(song).data())
    }

    func testLegacyAudioProjectMigratesTrims() throws {
        let url = try writeStem()
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(bars: 1)
        try song.addStems([AudioStem.read(url, at: 120)])
        var project = try XCTUnwrap(JSONSerialization.jsonObject(with: MIDIProject(song).data()) as? [String: Any])
        var content = try XCTUnwrap(project["composition"] as? [String: Any])
        var tracks = try XCTUnwrap(content["stems"] as? [[String: Any]])
        tracks[0]["regions"] = nil
        tracks[0]["startTick"] = 120
        tracks[0]["trimIn"] = 430
        tracks[0]["trimOut"] = 8400
        content["stems"] = tracks
        project["composition"] = content
        project["version"] = 2
        let old = try MIDIProject.read(JSONSerialization.data(withJSONObject: project)).composition
        XCTAssertEqual(old.stems[0].regions, [AudioRegion(id: song.stems[0].id, startTick: 120, firstFrame: 430, endFrame: 8400)])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(old).data()).composition, old)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testStereoOutputScalesBounceAndPersistsWithUndo() throws {
        let url = try writeStem()
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(bars: 1)
        try song.addStems([AudioStem.read(url, at: 0)])
        let initial = try bounceSamples(song)
        let workspace = MIDIWorkspace(song)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        workspace.editing(true)
        workspace.composition.outputVolume = 0.8
        workspace.composition.outputVolume = 0.25
        workspace.editing(false)
        manager.endUndoGrouping()
        let loaded = try MIDIProject.read(MIDIProject(workspace.composition).data()).composition
        XCTAssertEqual(loaded.outputVolume, 0.25)
        let quiet = try bounceSamples(loaded)
        XCTAssertEqual(quiet.count, initial.count)
        XCTAssertLessThan(zip(quiet, initial).map { abs($0 - $1 * 0.25) }.max() ?? 1, 0.0001)
        manager.undo()
        XCTAssertEqual(workspace.composition, song)
        var blank = MIDIComposition()
        blank.outputVolume = 0.8
        XCTAssertTrue(MIDIProjectSession().hasChanges(blank))
        blank.outputVolume = 1.1
        XCTAssertThrowsError(try MIDIProject(blank).data())
    }

    @MainActor
    func testMixerReadsPostPanPeaksAndRespondsToOutputFaderDuringPlayback() async throws {
        let url = try writeStem(rate: 48000)
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(bars: 1, notes: [MIDINote(pitch: 60, startTick: 0)])
        try song.addStems([AudioStem.read(url, at: 0)])
        song.stems[0].pan = -1
        song.current.muted = true
        let transport = MIDITransport()
        try transport.play(song, cycle: 0..<480)
        defer { transport.stop() }
        func settle() async throws {
            for _ in 0..<16 {
                try await Task.sleep(for: .milliseconds(45))
                transport.update()
            }
        }
        try await settle()
        let track = try XCTUnwrap(transport.levels.tracks[song.stems[0].id])
        XCTAssertGreaterThan(track.left, 0.15)
        XCTAssertLessThan(track.right, 0.005)
        XCTAssertGreaterThan(transport.levels.master.left, 0.15)
        XCTAssertLessThan(transport.levels.tracks[song.current.id]?.left ?? 1, 0.001)
        let before = song
        song.outputVolume = 0
        song.current.muted = false
        try transport.synchronize(from: before, to: song)
        try await settle()
        XCTAssertTrue(transport.isPlaying)
        XCTAssertGreaterThan(transport.levels.tracks[song.current.id]?.left ?? 0, 0.001)
        XCTAssertLessThan(transport.levels.master.left, 0.06)
        transport.stop()
        XCTAssertEqual(transport.levels.master, StereoPeak())
        XCTAssertTrue(transport.levels.tracks.isEmpty)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testKeyboardMonitorOnEmptyTrackFollowsMixerAndSolo() async throws {
        var song = MIDIComposition()
        song.current.pan = 1
        song.current.volume = 0.7
        song.outputVolume = 0.5
        let piano = MIDILivePiano()
        try piano.prepare(song.current, mix: song.monitorMix)
        defer { piano.close() }
        try piano.noteOn(64, velocity: 110)
        try await Task.sleep(for: .milliseconds(350))
        piano.levels.update()
        let track = try XCTUnwrap(piano.levels.tracks[song.current.id])
        XCTAssertGreaterThan(track.right, 0.001)
        XCTAssertLessThan(track.left, 0.0001)
        XCTAssertEqual(piano.levels.master.right, track.right * 0.5, accuracy: 0.001)
        song.tracks.append(MIDITrack(solo: true))
        XCTAssertEqual(song.monitorMix.volume, 0)
        piano.apply(song.monitorMix)
        for _ in 0..<24 {
            try await Task.sleep(for: .milliseconds(30))
            piano.levels.update()
        }
        XCTAssertLessThan(piano.levels.master.right, track.right * 0.02)
        song.current.solo = true
        XCTAssertEqual(song.monitorMix.volume, 0.7)
        song.current.muted = true
        XCTAssertEqual(song.monitorMix.volume, 0)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testChannelEQResponseMatchesWAVAndBypassAtTwoFrequencies() throws {
        var eq = ChannelEQ()
        eq.bands[3].gain = -12
        var output = ChannelEQ()
        output.gain = -3
        let frequencies = [500.0, 1000.0]
        let curve = EQResponse.shared.measure(eq, frequencies: frequencies)
        let master = EQResponse.shared.measure(output, frequencies: frequencies)
        XCTAssertEqual(curve.count, 2)
        XCTAssertEqual(master.count, 2)
        guard curve.count == 2, master.count == 2 else { return }
        XCTAssertEqual(curve[0], -12, accuracy: 0.01)
        XCTAssertEqual(master[0], -3, accuracy: 0.01)
        for (index, hz) in frequencies.enumerated() {
            let url = try writeStem(frequency: hz)
            defer { try? FileManager.default.removeItem(at: url) }
            var song = MIDIComposition(bars: 1)
            try song.addStems([AudioStem.read(url, at: 0)])
            func rms(_ song: MIDIComposition) throws -> Double {
                let audio = try bounceSamples(song)
                return sqrt(audio[4410..<17640].reduce(0.0) { $0 + Double($1 * $1) } / 13230)
            }
            let initial = try rms(song)
            song.stems[0].equalizer = eq
            song.outputEQ = output
            let saved = try MIDIProject.read(MIDIProject(song).data()).composition
            XCTAssertEqual(saved, song)
            let measured = try rms(saved)
            XCTAssertEqual(20 * log10(measured / initial), curve[index] + master[index], accuracy: 0.1)
            song.stems[0].equalizer?.bypassed = true
            song.outputEQ = nil
            XCTAssertEqual(try rms(song), initial, accuracy: 0.00001)
        }
    }

    @MainActor
    func testChannelEQTracksLiveAndRejectsMalformedBands() async throws {
        let url = try writeStem(frequency: 500)
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(bars: 1)
        try song.addStems([AudioStem.read(url, at: 0)])
        let transport = MIDITransport()
        try transport.play(song, cycle: 0..<480)
        defer { transport.stop() }
        try await Task.sleep(for: .milliseconds(350))
        transport.update()
        let before = transport.levels.master.left
        let original = song
        var eq = ChannelEQ()
        eq.bands[3].gain = -12
        song.stems[0].equalizer = eq
        try transport.synchronize(from: original, to: song)
        for _ in 0..<18 {
            try await Task.sleep(for: .milliseconds(45))
            transport.update()
        }
        XCTAssertTrue(transport.isPlaying)
        XCTAssertGreaterThan(before, 0.25)
        XCTAssertEqual(transport.levels.master.left / before, 0.25, accuracy: 0.08)
        song.current.equalizer = eq
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        song.current.equalizer?.bands.removeLast()
        XCTAssertThrowsError(try MIDIProject(song).data())
        song.current.equalizer = nil
        song.stems[0].equalizer?.bands[3].width = 0
        XCTAssertThrowsError(try MIDIProject(song).data())
        song.stems[0].equalizer = nil
        song.outputEQ = eq
        song.outputEQ?.bands[0].frequency = 22050
        XCTAssertThrowsError(try MIDIProject(song).data())
    }
}

extension MIDICompositionTests {
    @MainActor
    func testInstrumentEQAttenuatesRenderedNotesAndKeyboard() async throws {
        var song = MIDIComposition(bars: 1, notes: [MIDINote(pitch: 60, startTick: 0)])
        let dry = try bounceSamples(song)
        var eq = ChannelEQ()
        eq.gain = -12
        song.current.equalizer = eq
        let wet = try bounceSamples(song)
        func power(_ samples: [Float]) -> Double { samples.reduce(0.0) { $0 + Double($1 * $1) } }
        XCTAssertEqual(10 * log10(power(wet) / power(dry)), -12, accuracy: 0.6)
        let player = MIDILivePiano()
        defer { player.close() }
        try player.prepare(song.current, mix: song.monitorMix)
        try player.noteOn(60, velocity: 100)
        try await Task.sleep(for: .milliseconds(350))
        player.levels.update()
        let attenuated = player.levels.master.left
        player.close()
        song.current.equalizer?.bypassed = true
        try player.prepare(song.current, mix: song.monitorMix)
        try player.noteOn(60, velocity: 100)
        try await Task.sleep(for: .milliseconds(350))
        player.levels.update()
        XCTAssertGreaterThan(attenuated, 0.0001)
        XCTAssertEqual(20 * log10(attenuated / player.levels.master.left), -12, accuracy: 1)
    }
}

extension MIDICompositionTests {
    @MainActor
    func testEQEditorBindingFollowsTrackIdentityAndResetsOnlyItsTarget() throws {
        let source = try writeStem()
        defer { try? FileManager.default.removeItem(at: source) }
        var initial = MIDIComposition()
        initial.tracks.append(MIDITrack(program: 24))
        try initial.addStems([AudioStem.read(source, at: 0)])
        let workspace = MIDIWorkspace(initial)
        let binding = Binding(get: { workspace.composition }, set: { workspace.composition = $0 })
        let guitar = EQTarget.track(initial.tracks[1].id).binding(in: binding)
        let audio = EQTarget.track(initial.stems[0].id).binding(in: binding)
        let stereo = EQTarget.output.binding(in: binding)
        workspace.composition.tracks.swapAt(0, 1)
        guitar.wrappedValue.bands[1].gain = 3
        audio.wrappedValue.bands[0].enabled = true
        stereo.wrappedValue.gain = -2
        XCTAssertEqual(workspace.composition.tracks[0].equalizer?.bands[1].gain, 3)
        XCTAssertNil(workspace.composition.tracks[1].equalizer)
        XCTAssertEqual(workspace.composition.stems[0].equalizer?.bands[0].enabled, true)
        XCTAssertEqual(workspace.composition.outputEQ?.gain, -2)
        guitar.wrappedValue = ChannelEQ()
        XCTAssertNil(workspace.composition.tracks[0].equalizer)
        workspace.composition.stems.removeAll()
        audio.wrappedValue.gain = 5
        XCTAssertTrue(workspace.composition.stems.isEmpty)
        XCTAssertEqual(stereo.wrappedValue.gain, -2)
    }
}

extension MIDICompositionTests {
    func testAnalyzerUsesStereoPowerAndLatestWindowAtBothSampleRates() throws {
        for rate in [44100.0, 48000.0] {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 10000))
            let channels = try XCTUnwrap(buffer.floatChannelData)
            let capture = SpectrumCapture()
            for resolution in SpectrumResolution.allCases {
                let fft = SpectrumFFT(resolution)
                var frame = 0
                for length in [73, 819, 492, 4096, 3840] {
                    buffer.frameLength = UInt32(length)
                    for i in 0..<length {
                        channels[0][i] = Float(sin(2 * .pi * 997 * Double(frame + i) / rate)) * 0.5
                        channels[1][i] = -channels[0][i]
                    }
                    frame += length
                    capture.append(buffer)
                }
                let tone = try XCTUnwrap(fft.measure(capture))
                XCTAssertEqual(tone.peakHz, 997, accuracy: 0.6)
                XCTAssertEqual(tone.peakDB, -6.02, accuracy: 0.35)
                XCTAssertNil(fft.measure(capture))
                buffer.frameLength = 10000
                for i in 0..<10000 {
                    channels[0][i] = 0
                    channels[1][i] = Float(sin(2 * .pi * 2400 * Double(i) / rate)) * 0.25
                }
                capture.append(buffer)
                let right = try XCTUnwrap(fft.measure(capture))
                XCTAssertEqual(right.peakHz, 2400, accuracy: 0.6)
                XCTAssertEqual(right.peakDB, -12.04, accuracy: 0.35)
                channels[1].update(repeating: 0, count: 10000)
                capture.append(buffer)
                XCTAssertEqual(fft.measure(capture), SpectrumFrame())
            }
        }
    }

    @MainActor
    func testAnalyzerSwitchesLiveBetweenTrackAndOutputWithoutAffectingMeters() async throws {
        let url = try writeStem(frequency: 500)
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(bars: 1)
        try song.addStems([AudioStem.read(url, at: 0)])
        var cut = ChannelEQ()
        cut.bands[3].gain = -12
        song.stems[0].equalizer = cut
        var output = ChannelEQ()
        output.gain = -6
        song.outputEQ = output
        let transport = MIDITransport()
        try transport.play(song, cycle: 0..<480)
        defer { transport.stop() }
        let fft = SpectrumFFT(.medium)
        let track = EQTarget.track(song.stems[0].id)
        func read(_ target: EQTarget, _ position: SpectrumPosition) async throws -> Double {
            let capture = try XCTUnwrap(transport.levels.analyze(target, at: position))
            XCTAssertTrue(transport.levels.analyze(target, at: position) === capture)
            try await Task.sleep(for: .milliseconds(420))
            transport.update()
            let frame = try XCTUnwrap(fft.measure(capture))
            XCTAssertEqual(frame.peakHz, 500, accuracy: 1)
            XCTAssertTrue(transport.isPlaying)
            XCTAssertGreaterThan(transport.levels.tracks[song.stems[0].id]?.left ?? 0, 0.01)
            return frame.peakDB
        }
        let dry = try await read(track, .pre)
        let wet = try await read(track, .post)
        let sum = try await read(.output, .pre)
        let final = try await read(.output, .post)
        XCTAssertEqual(wet - dry, -12, accuracy: 0.4)
        XCTAssertEqual(sum, wet, accuracy: 0.4)
        XCTAssertEqual(final - sum, -6, accuracy: 0.4)
        transport.levels.stopAnalysis()
        XCTAssertNil(transport.levels.analyze(.track(UUID()), at: .pre))
        let again = try await read(track, .post)
        XCTAssertEqual(again, wet, accuracy: 0.4)
    }
}

extension MIDICompositionTests {
    func testSpectrumPitchLabelsMatchPianoRoll() {
        XCTAssertEqual(SpectrumFrame.noteName(at: 261.6), "C4")
        XCTAssertEqual(SpectrumFrame.noteName(at: 440), "A4")
        XCTAssertEqual(SpectrumFrame.noteName(at: 523.2), "C5")
        XCTAssertEqual(SpectrumFrame.noteName(at: 277.18), MIDINote.name(61))
        XCTAssertEqual(SpectrumFrame.noteName(at: 0), "—")
        XCTAssertEqual(SpectrumFrame.noteName(at: .nan), "—")
    }
}

extension MIDICompositionTests {
    func testChordVocabularyCoversEveryBuiltQualityAndRoot() {
        for quality in ChordQuality.allCases {
            for pitch in 48..<60 {
                let root = MIDINote(pitch: pitch, startTick: 10)
                var song = MIDIComposition(notes: [root])
                let ids = song.buildChord(from: root, quality: quality)
                let chord = MIDIChord(root: pitch % 12, quality: quality, bass: pitch % 12)
                XCTAssertTrue(song.current.selectedChords(ids).contains(chord), chord.name)
                XCTAssertEqual(song.current.chord(at: 10), chord)
                XCTAssertNil(song.current.chord(at: 490))
            }
        }
        XCTAssertEqual(MIDIChord.matches([60, 67, 64, 72]).first?.name, "C")
        XCTAssertEqual(MIDIChord.matches([52, 60, 67]).first?.name, "C/E")
        XCTAssertEqual(MIDIChord.matches([54, 62, 69]).first?.name, "D/F♯")
        XCTAssertEqual(MIDIChord.matches([63, 67, 72]).first?.name, "Cm/E♭")
        XCTAssertEqual(MIDIChord.matches([60, 64, 67, 69]).map(\.name), ["C6", "Am7/C"])
        XCTAssertEqual(MIDIChord.matches([57, 60, 64, 67]).first?.name, "Am7")
        XCTAssertTrue(MIDIChord.matches([60, 64, 72]).isEmpty)
        XCTAssertTrue(MIDIChord.matches([60, 61, 62]).isEmpty)
    }

    func testChordOverlapLoopSelectionAndInversion() {
        var part = MIDITrack(notes: [MIDINote(pitch: 60, startTick: 0, durationTicks: 120, velocity: 71),
                                     MIDINote(pitch: 64, startTick: 30), MIDINote(pitch: 67, startTick: 119)])
        let ids = Set(part.notes.map(\.id))
        let initial = part.notes
        XCTAssertEqual(part.selectedChords(ids).first?.name, "C")
        XCTAssertTrue(part.invert(ids, up: true))
        XCTAssertEqual(part.selectedChords(ids).first?.name, "C/E")
        XCTAssertTrue(part.invert(ids, up: false))
        XCTAssertEqual(part.notes, initial)
        part.setLoop(part.id, until: 3440, limit: 2)
        XCTAssertEqual(part.chord(at: 1920 + 119)?.name, "C")
        XCTAssertNil(part.chord(at: 1920 + 120))
        part.notes[2].startTick = 120
        XCTAssertTrue(part.selectedChords(ids).isEmpty)
        XCTAssertFalse(part.invert(ids, up: true))
        part.notes = initial
        part.drums = true
        XCTAssertNil(part.chord(at: 119))
        XCTAssertTrue(part.selectedChords(ids).isEmpty)
    }

    func testChordInputTracksSustainedAndReplayedNotes() {
        var input = ChordInput()
        input.receive(.pedal(true))
        for pitch in [60, 64, 67, 71] {
            input.receive(.press(pitch, 80))
            input.receive(.lift(pitch))
        }
        XCTAssertEqual(input.label, "Cmaj7")
        input.receive(.press(64, 90))
        input.receive(.pedal(false))
        XCTAssertEqual(input.velocities, [64: 90])
        XCTAssertEqual(input.label, "E4")
        input.receive(.lift(64))
        XCTAssertEqual(input.label, "")
    }
}

extension MIDICompositionTests {
    func testStepEntryCommitsOnFinalReleaseAndCancelsWithoutWriting() {
        var input = ChordInput()
        var step = MIDIStepInput()
        func send(_ event: MIDITake.Event) -> [Int: Int]? {
            input.receive(event)
            return step.receive(event, sounding: input)
        }
        XCTAssertNil(send(.press(60, 110)))
        XCTAssertNil(send(.press(64, 82)))
        XCTAssertNil(send(.lift(60)))
        XCTAssertEqual(send(.lift(64)), [60: 110, 64: 82])
        XCTAssertNil(send(.pedal(true)))
        XCTAssertNil(send(.press(67, 99)))
        XCTAssertNil(send(.lift(67)))
        XCTAssertNil(send(.press(71, 85)))
        XCTAssertNil(send(.lift(71)))
        XCTAssertEqual(send(.pedal(false)), [67: 99, 71: 85])
        XCTAssertNil(send(.press(72, 65)))
        step.cancel()
        XCTAssertNil(send(.lift(72)))
    }

    @MainActor
    func testStepEntryIsAtomicAndPreservesExportAndUndo() throws {
        let initial = MIDIComposition(bars: 1)
        let workspace = MIDIWorkspace(initial)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        let ids = try XCTUnwrap(workspace.composition.insertStep([60: 72, 64: 98, 67: 100], at: 1760, length: 160))
        manager.endUndoGrouping()
        var song = workspace.composition
        XCTAssertEqual(song.current.selectedChords(ids).first?.name, "C")
        XCTAssertEqual(song.bars, 2)
        XCTAssertEqual(song.notes.map(\.velocity), [72, 98, 100])
        XCTAssertTrue(song.notes.allSatisfy { $0.startTick == 1760 && $0.durationTicks == 160 })
        XCTAssertNil(song.insertStep([63: 85, 64: 90], at: 1870, length: 120))
        XCTAssertNil(song.insertStep([60: 88], at: 1920 * 1024 - 10, length: 120))
        XCTAssertEqual(song, workspace.composition)
        XCTAssertEqual(song.insertStep([:], at: 1920, length: 480), [])
        let saved = try MIDIProject.read(MIDIProject(song).data()).composition
        XCTAssertEqual(saved.current.chord(at: 1760)?.name, "C")
        let midi = try MIDIComposition.readMIDI(saved.midiData())
        let exported = midi.notes.sorted { $0.pitch < $1.pitch }
        XCTAssertEqual(exported.map(\.pitch), [60, 64, 67])
        XCTAssertEqual(exported.map(\.velocity), [72, 98, 100])
        XCTAssertTrue(exported.allSatisfy { $0.startTick == 1760 && $0.durationTicks == 160 })
        manager.undo()
        XCTAssertEqual(workspace.composition, initial)
        manager.redo()
        XCTAssertEqual(workspace.composition, song)
    }
}

extension MIDICompositionTests {
    func testStepInputProgressionRoundTripsWithInversionAndRest() throws {
        var song = MIDIComposition(bars: 2)
        let first = try XCTUnwrap(song.insertStep([60: 90, 64: 82, 67: 92], at: 0, length: 480))
        XCTAssertTrue(song.current.invert(first, up: true))
        XCTAssertNotNil(song.insertStep([62: 86, 65: 77, 69: 92, 72: 95], at: 480, length: 480))
        XCTAssertNotNil(song.insertStep([:], at: 960, length: 480))
        XCTAssertNotNil(song.insertStep([60: 89, 64: 72, 67: 87, 71: 86], at: 1440, length: 480))
        let imported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(imported.notes.count, 11)
        XCTAssertEqual([0, 480, 960, 1440, 1920].map { imported.current.chord(at: $0)?.name },
                       ["C/E", "Dm7", nil, "Cmaj7", nil])
        XCTAssertEqual(imported.notes.first { $0.pitch == 72 && $0.startTick == 0 }?.velocity, 90)
    }

    func testStepInputRejectsRepeatingConflictWithoutUnlinking() throws {
        var song = MIDIComposition(bars: 2, notes: [MIDINote(pitch: 60, startTick: 0)])
        song.current.setLoop(song.current.id, until: 3840, limit: 2)
        let original = song
        XCTAssertNil(song.insertStep([60: 96, 64: 85], at: 1920, length: 480))
        XCTAssertEqual(song, original)
        XCTAssertNotNil(song.insertStep([64: 85, 67: 95], at: 1920, length: 480))
        XCTAssertTrue(song.current.loopedRegions.isEmpty)
        XCTAssertNil(song.current.chord(at: 0))
        XCTAssertEqual(song.current.chord(at: 1920)?.name, "C")
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }
}

extension MIDICompositionTests {
    func testChordSymbolsAndVoicingsRoundTrip() throws {
        for quality in ChordQuality.allCases {
            for root in 0..<12 {
                for interval in quality.intervals {
                    let chord = MIDIChord(root: root, quality: quality, bass: (root + interval) % 12)
                    XCTAssertEqual(MIDIChord(symbol: chord.name), chord, chord.name)
                    XCTAssertEqual(chord.pitches[0] % 12, chord.bass)
                    XCTAssertTrue(MIDIChord.matches(chord.pitches).contains(chord))
                }
            }
        }
        XCTAssertEqual(MIDIChord(symbol: "Bbmaj7/D")?.name, "B♭maj7/D")
        XCTAssertEqual(MIDIChord(symbol: "G/b")?.name, "G/B")
        XCTAssertEqual(MIDIChord(symbol: "D/F#")?.name, "D/F♯")
        XCTAssertEqual(MIDIChord(symbol: "C/D")?.pitches.first, 38)
        XCTAssertNil(ChordBlock.progression("C | Dm7 Q", startingAt: 0, length: 480))
        XCTAssertNil(ChordBlock.progression("C", startingAt: 1024 * 1920 - 1, length: 480))
    }

    @MainActor
    func testChordTrackSplitsWritesAndPersistsWithoutChangingNotes() throws {
        var song = MIDIComposition(bars: 1, notes: [MIDINote(pitch: 60, startTick: 0)])
        let chords = try XCTUnwrap(ChordBlock.progression("Cmaj7 | Am7 Dm7 G7", startingAt: 0, length: 1920))
        XCTAssertTrue(song.writeChords(chords))
        XCTAssertEqual(song.bars, 4)
        XCTAssertEqual(song.requiredBars(at: 120), 4)
        XCTAssertTrue(MIDIProjectSession().hasChanges(song))
        let workspace = MIDIWorkspace(song)
        let undo = UndoManager()
        undo.groupsByEvent = false
        workspace.undoManager = undo
        undo.beginUndoGrouping()
        let insert = try XCTUnwrap(ChordBlock.progression("F, G/B", startingAt: 480, length: 480))
        XCTAssertTrue(workspace.composition.writeChords(insert))
        undo.endUndoGrouping()
        let edited = workspace.composition
        XCTAssertEqual(edited.chords.map(\.chord.name), ["Cmaj7", "F", "G/B", "Cmaj7", "Am7", "Dm7", "G7"])
        XCTAssertEqual(edited.chords.prefix(4).map(\.durationTicks), [480, 480, 480, 480])
        XCTAssertEqual(edited.notes, song.notes)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(edited).data()).composition, edited)
        undo.undo()
        XCTAssertEqual(workspace.composition, song)
        undo.redo()
        XCTAssertEqual(workspace.composition, edited)
        var bad = edited
        bad.chords[0].durationTicks = Int.max
        XCTAssertThrowsError(try MIDIProject(bad).data())
        bad = edited
        bad.chords[1].startTick = 0
        XCTAssertThrowsError(try MIDIProject(bad).data())
    }

    func testChordTrackAnalyzesRepeatedRegionsAndRendersGapsAndInversions() throws {
        var song = MIDIComposition(bars: 4)
        var blocks = try XCTUnwrap(ChordBlock.progression("C/E Dm7 F G7", startingAt: 1920, length: 480))
        blocks.remove(at: 2)
        song.current = song.chordInstrument(blocks)
        let id = try XCTUnwrap(song.current.regions.first?.id)
        song.current.setLoop(id, until: 5760, limit: 4)
        let key = RegionKey(track: song.current.id, region: id)
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: [key]))
        let events = song.analyzedChords(group)
        XCTAssertEqual(events.map(\.startTick), [1920, 2400, 3360, 3840, 4320, 5280])
        XCTAssertEqual(events.map(\.chord.name), ["C/E", "Dm7", "G7", "C/E", "Dm7", "G7"])
        let before = song.current
        XCTAssertTrue(song.writeChords(events))
        XCTAssertEqual(before, song.current)
        var excerpt = MIDIComposition(bars: 2)
        excerpt.current = song.chordInstrument(events, offset: 1920)
        let imported = try MIDIComposition.readMIDI(excerpt.midiData())
        XCTAssertEqual(imported.current.chord(at: 0)?.name, "C/E")
        XCTAssertEqual(imported.current.chord(at: 480)?.name, "Dm7")
        XCTAssertNil(imported.current.chord(at: 960))
        XCTAssertEqual(imported.current.chord(at: 3839)?.name, "G7")
    }

    func testAccompanimentPatternsRespectGapsBassAndShortEndings() throws {
        var song = MIDIComposition()
        var blocks = try XCTUnwrap(ChordBlock.progression("C/E F G7", startingAt: 120, length: 1000))
        blocks.remove(at: 1)
        song.chords = blocks
        for pattern in Accompaniment.allCases {
            song.addAccompaniment(pattern)
            XCTAssertEqual(song.current.accompaniment, pattern)
            XCTAssertTrue(song.notes.allSatisfy { note in
                blocks.contains { $0.ticks.contains(note.startTick) && note.startTick + note.durationTicks <= $0.endTick }
            })
            XCTAssertEqual(song.notes.count, [Accompaniment.sustained: 7, .pulse: 21, .broken: 10, .bass: 4][pattern])
            if pattern == .broken { XCTAssertEqual(song.notes.prefix(5).map(\.pitch), [40, 48, 55, 40, 48]) }
            if pattern == .bass { XCTAssertEqual(song.notes.map(\.pitch), [40, 40, 43, 43]) }
        }
        let loaded = try MIDIProject.read(MIDIProject(song).data()).composition
        XCTAssertEqual(loaded, song)
        let midi = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(midi.tracks.flatMap(\.notes).count, 42)
        XCTAssertTrue(midi.tracks.allSatisfy { $0.accompaniment == nil })
    }

    @MainActor
    func testAccompanimentFollowsUntilEditedAndUndoesAsOneChange() throws {
        var song = MIDIComposition()
        song.chords = try XCTUnwrap(ChordBlock.progression("C Dm", startingAt: 0, length: 960))
        song.addAccompaniment(.sustained)
        song.current.volume = 0.4
        song.current.program = 24
        song.duplicateTrack(song.active)
        XCTAssertEqual(song.current.accompaniment, .sustained)
        song.notes[0].velocity = 60
        XCTAssertNil(song.current.accompaniment)
        let detached = song.current
        let workspace = MIDIWorkspace(song)
        let undo = UndoManager()
        undo.groupsByEvent = false
        workspace.undoManager = undo
        undo.beginUndoGrouping()
        workspace.composition.chords[0].chord = try XCTUnwrap(MIDIChord(symbol: "Fmaj7"))
        undo.endUndoGrouping()
        let changed = workspace.composition
        let linked = changed.tracks[1]
        XCTAssertEqual(linked.chord(at: 0)?.name, "Fmaj7")
        XCTAssertEqual(linked.volume, 0.4)
        XCTAssertEqual(linked.program, 24)
        XCTAssertEqual(linked.regions.first?.id, song.tracks[1].regions.first?.id)
        XCTAssertEqual(changed.current, detached)
        undo.undo()
        XCTAssertEqual(workspace.composition, song)
        undo.redo()
        XCTAssertEqual(workspace.composition, changed)
        song.chords.removeAll()
        XCTAssertTrue(song.tracks[1].notes.isEmpty)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        song.chords = changed.chords
        XCTAssertEqual(song.tracks[1].notes.count, 7)
        song.tracks[1].regionLayout?[0].durationTicks += 120
        XCTAssertNil(song.tracks[1].accompaniment)
        song.tracks[1].accompaniment = .sustained
        XCTAssertThrowsError(try MIDIProject(song).data())
    }

    func testPerformanceSectionsSplitMergeAndReset() throws {
        let base = PlayingStyle(pattern: .sustained)
        let bass = PlayingStyle(pattern: .bass, intensity: 20, complexity: .busy)
        let arp = PlayingStyle(pattern: .broken, intensity: 100, complexity: .busy)
        var map = PerformanceMap(base: base)
        map.set(bass, in: 480..<3360)
        map.set(arp, in: 960..<1920)
        XCTAssertEqual(map.sections.map(\.ticks), [480..<960, 960..<1920, 1920..<3360])
        XCTAssertEqual(map.style(at: 1920), bass)
        let blocks = try XCTUnwrap(ChordBlock.progression("C/E", startingAt: 0, length: 3840))
        let events = map.events(for: blocks)
        XCTAssertEqual(events.filter { $0.startTick < 480 }.map(\.durationTicks), [480, 480, 480])
        let run = events.filter { (960..<1920).contains($0.startTick) }
        XCTAssertEqual(run.map(\.pitch), [40, 48, 55, 48, 40, 48, 55, 48])
        XCTAssertEqual(run.first?.velocity, 127)
        XCTAssertEqual(events.first { $0.startTick == 480 }?.velocity, 66)
        XCTAssertEqual(events.first { $0.startTick == 2400 }?.pitch, 52)
        var mixed = map
        mixed.edit(0..<3360) { $0.intensity = 27 }
        XCTAssertEqual(mixed.sections.map(\.style.pattern), [.sustained, .bass, .broken, .bass])
        XCTAssertTrue(mixed.sections.allSatisfy { $0.style.intensity == 27 })
        XCTAssertEqual(mixed.base, base)
        map.set(bass, in: 960..<1920)
        XCTAssertEqual(map.sections.map(\.ticks), [480..<3360])
        map.set(nil, in: 0..<3840)
        XCTAssertTrue(map.sections.isEmpty)
        XCTAssertEqual(map.events(for: blocks).count, 3)
    }

    func testPerformanceSurvivesChordsProjectDuplicationAndMIDIExport() throws {
        var song = MIDIComposition(bars: 4)
        song.chords = try XCTUnwrap(ChordBlock.progression("C Dm G7 C", startingAt: 0, length: 1920))
        song.addAccompaniment(.pulse)
        var map = try XCTUnwrap(song.current.playingMap)
        map.base.intensity = 30
        map.set(PlayingStyle(pattern: .broken, intensity: 62, complexity: .simple), in: 1920..<3840)
        song.current.perform(map, over: song.chords)
        song.duplicateTrack(song.active)
        song.chords[1].chord = try XCTUnwrap(MIDIChord(symbol: "Am"))
        XCTAssertEqual(song.current.performance, map)
        XCTAssertEqual(song.notes.filter { (1920..<3840).contains($0.startTick) }.map(\.pitch), [57, 60, 64, 57])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        let imported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(imported.notes.first?.velocity, 76)
        XCTAssertEqual(imported.notes.first { $0.startTick == 1920 }?.velocity, 108)
        song.current.notes[0].pitch += 1
        XCTAssertNil(song.current.performance)
        song.chords = []
        XCTAssertEqual(song.requiredBars(at: 120), 4)
        song.deleteTrack(song.active)
        XCTAssertEqual(song.requiredBars(at: 120), 2)
        song.tracks[1].performance?.base.intensity = 101
        XCTAssertThrowsError(try MIDIProject(song).data())
    }

    @MainActor
    func testLoopEditsReachSamplerWithoutResettingClockOrStem() async throws {
        let url = try writeStem(rate: 48000)
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(bpm: 120, bars: 2)
        try song.addStems([AudioStem.read(url, at: 480)])
        let transport = MIDITransport()
        try transport.play(song, cycle: 480..<960)
        defer { transport.stop() }
        let levels = transport.levels
        func monitor() async throws -> Float {
            var peak: Float = 0
            for _ in 0..<16 {
                try await Task.sleep(for: .milliseconds(50))
                transport.update()
                XCTAssertTrue(transport.isPlaying)
                XCTAssertTrue(transport.levels === levels)
                XCTAssertTrue((480...960).contains(transport.tick(bpm: 120)))
                peak = max(peak, levels.tracks[song.current.id]?.left ?? 0)
            }
            XCTAssertGreaterThan(levels.tracks[song.stems[0].id]?.left ?? 0, 0.01)
            return peak
        }
        let empty = song
        let silent = try await monitor()
        XCTAssertLessThan(silent, 0.001)
        song.notes = [MIDINote(pitch: 67, startTick: 720, durationTicks: 120)]
        try transport.synchronize(from: empty, to: song)
        let sounding = try await monitor()
        XCTAssertGreaterThan(sounding, 0.001)
        try transport.synchronize(from: song, to: empty)
        _ = try await monitor()
        let muted = try await monitor()
        XCTAssertLessThan(muted, 0.001)
        try transport.synchronize(from: empty, to: song)
        let restored = try await monitor()
        XCTAssertGreaterThan(restored, 0.001)
    }

    func testLiveEventReplacementMatchesFreshScheduleForCycleAndCountIn() throws {
        var song = MIDIComposition(bars: 3)
        song.chords = try XCTUnwrap(ChordBlock.progression("C Am Dm G7", startingAt: 0, length: 960))
        song.addAccompaniment(.sustained)
        let original = song.current
        var map = try XCTUnwrap(original.playingMap)
        map.edit(317..<3013) { $0.pattern = .broken; $0.complexity = .busy }
        song.current.perform(map, over: song.chords)
        let changed = song.current
        let sequence = AVAudioSequencer(audioEngine: AVAudioEngine())
        func snapshot(_ track: AVMusicTrack) -> [String] {
            var notes = [String]()
            track.enumerateEvents(in: AVMakeBeatRange(0, 24)) { event, time, _ in
                if let note = event as? AVMIDINoteEvent {
                    notes.append("\(time.pointee) \(note.key) \(note.velocity) \(note.duration)")
                }
            }
            return notes.sorted()
        }
        for loop in [false, true] {
            let window = PlaybackWindow(end: 5760, start: 120, cycle: loop ? 120..<3199 : nil, leadInBeats: loop ? 0 : 4)
            let track = sequence.createAndAppendTrack()
            window.write(original, to: track)
            let baseline = snapshot(track)
            let fresh = sequence.createAndAppendTrack()
            window.write(changed, to: fresh)
            for _ in 0..<3 {
                window.replace(original, with: changed, on: track)
                XCTAssertEqual(snapshot(track), snapshot(fresh))
                window.replace(changed, with: original, on: track)
                XCTAssertEqual(snapshot(track), baseline)
                XCTAssertEqual(track.isLoopingEnabled, loop)
                XCTAssertEqual(track.lengthInBeats, fresh.lengthInBeats)
            }
        }
    }

    @MainActor
    func testLiveInsertChasesHeldNotesAndKeepsLinearClockMoving() async throws {
        var song = MIDIComposition(bars: 4)
        let transport = MIDITransport()
        transport.seek(to: 1920, in: song)
        try transport.play(song)
        defer { transport.stop() }
        try await Task.sleep(for: .milliseconds(180))
        let initial = transport.tick(bpm: 120)
        let empty = song
        song.notes = [MIDINote(pitch: 67, startTick: 0, durationTicks: 5760)]
        try transport.synchronize(from: empty, to: song)
        try await Task.sleep(for: .milliseconds(300))
        transport.update()
        XCTAssertGreaterThan(transport.levels.tracks[song.current.id]?.left ?? 0, 0.001)
        let elapsed = transport.tick(bpm: 120) - initial
        XCTAssertGreaterThan(elapsed, 200)
        XCTAssertLessThan(elapsed, 600)
        try transport.synchronize(from: song, to: empty)
        XCTAssertTrue(transport.isPlaying)
    }

    @MainActor
    func testLiveTempoKeepsCursorAndChangesBeatRate() async throws {
        var song = MIDIComposition(bpm: 120, bars: 8, notes: [MIDINote(pitch: 60, startTick: 3840, durationTicks: 7680)])
        let transport = MIDITransport()
        transport.seek(to: 3840, in: song)
        try transport.play(song, metronome: true)
        defer { transport.stop() }
        let levels = transport.levels
        try await Task.sleep(for: .milliseconds(230))
        for bpm in [60, 180, 120] {
            let before = song
            let tick = transport.tick(bpm: before.bpm)
            song.bpm = bpm
            try transport.synchronize(from: before, to: song)
            XCTAssertTrue(transport.isPlaying)
            XCTAssertTrue(levels === transport.levels)
            XCTAssertEqual(transport.tick(bpm: bpm), tick, accuracy: 35)
            let start = ProcessInfo.processInfo.systemUptime
            try await Task.sleep(for: .milliseconds(350))
            transport.update()
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            XCTAssertEqual(Double(transport.tick(bpm: bpm) - tick), elapsed * Double(bpm) * 8, accuracy: 50)
            XCTAssertEqual(transport.position * Double(bpm) * 8, Double(transport.tick(bpm: bpm)), accuracy: 25)
        }
    }

    @MainActor
    func testLiveTempoRetainsCyclePhaseAndStemAtOriginalRate() async throws {
        let url = try writeStem(rate: 48000)
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(bpm: 120, bars: 4)
        try song.addStems([AudioStem.read(url, at: 1920)])
        let id = song.stems[0].id
        let transport = MIDITransport()
        try transport.play(song, cycle: 1920..<2880)
        defer { transport.stop() }
        let levels = transport.levels
        try await Task.sleep(for: .milliseconds(270))
        let before = song
        let tick = transport.tick(bpm: 120)
        song.bpm = 60
        try transport.synchronize(from: before, to: song)
        XCTAssertEqual(transport.tick(bpm: 60), tick, accuracy: 45)
        var early: Float = 0, late: Float = 0
        for _ in 0..<52 {
            try await Task.sleep(for: .milliseconds(45))
            transport.update()
            XCTAssertTrue(levels === transport.levels)
            XCTAssertTrue(transport.isPlaying)
            let now = transport.tick(bpm: 60)
            XCTAssertTrue((1920...2880).contains(now))
            if (1970...2110).contains(now) { early = max(early, levels.tracks[id]?.left ?? 0) }
            if (2690...2840).contains(now) { late = max(late, levels.tracks[id]?.left ?? 0) }
        }
        XCTAssertGreaterThan(early, 0.1)
        XCTAssertLessThan(late, 0.02)
    }

    func testTempoTapsIgnoreBounceAndMissedBeatAndResetAfterPause() {
        var taps = TempoTaps()
        XCTAssertNil(taps.tap(at: 0))
        XCTAssertNil(taps.tap(at: 0.5))
        XCTAssertNil(taps.tap(at: 0.54))
        XCTAssertEqual(taps.tap(at: 1), 120)
        XCTAssertEqual(taps.tap(at: 2), 120)
        XCTAssertNil(taps.tap(at: 6))
        XCTAssertNil(taps.tap(at: 6.75))
        XCTAssertEqual(taps.tap(at: 7.5), 80)
    }

    @MainActor
    func testLiveAudioEditsMoveOneStemOutOfCycleAndBackWithoutStoppingTheOther() async throws {
        let url = try writeStem(rate: 48000)
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(bpm: 120, bars: 4)
        try song.addStems([AudioStem.read(url, at: 0), AudioStem.read(url, at: 0)])
        let first = song.stems[0].id
        let second = song.stems[1].id
        let transport = MIDITransport()
        try transport.play(song, cycle: 0..<480)
        defer { transport.stop() }
        let levels = transport.levels
        func sample(_ count: Int) async throws -> Float {
            for _ in 0..<count {
                try await Task.sleep(for: .milliseconds(50))
                transport.update()
                XCTAssertTrue(transport.isPlaying)
                XCTAssertTrue(transport.levels === levels)
            }
            XCTAssertGreaterThan(levels.tracks[second]?.left ?? 0, 0.1)
            return levels.tracks[first]?.left ?? 0
        }
        let initial = try await sample(6)
        XCTAssertGreaterThan(initial, 0.1)
        let original = song
        song.stems[0].regions[0].startTick = 960
        try transport.synchronize(from: original, to: song)
        let moved = try await sample(24)
        XCTAssertLessThan(moved, 0.02)
        var trimmed = original
        trimmed.stems[0].regions[0].endFrame = 12000
        try transport.synchronize(from: song, to: trimmed)
        let back = try await sample(12)
        XCTAssertGreaterThan(back, 0.1)
        for i in 1...10 {
            let old = trimmed
            trimmed.stems[0].regions[0].startTick = i * 12
            try transport.synchronize(from: old, to: trimmed)
        }
        let shifted = try await sample(12)
        XCTAssertGreaterThan(shifted, 0.1)
    }

    @MainActor
    func testFailedLiveInstrumentLoadDoesNotAddAMixerStrip() throws {
        let original = MIDIComposition(bars: 1, notes: [.init(pitch: 60, startTick: 0)])
        let transport = MIDITransport()
        try transport.play(original, cycle: 0..<480)
        defer { transport.stop() }
        let levels = transport.levels
        var edited = original
        edited.duplicateTrack(0)
        let missing = SoundBankSource(id: UUID(), name: "Missing", bookmark: Data(), scoped: false)
        edited.current.customPatch = SoundBankPatch(source: missing, msb: 121, name: "Missing")
        XCTAssertThrowsError(try transport.synchronize(from: original, to: edited)) { error in
            guard case SoundBankSource.Failure.missing = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        // A failed synchronization stops playback. Inspect the original mixer,
        // not the fresh one created by stop().
        levels.update()
        XCTAssertEqual(Set(levels.tracks.keys), [original.current.id])
    }

    @MainActor
    func testJoinAndRemoveLiveInstrumentsDuringCycle() async throws {
        var song = MIDIComposition(bpm: 120, bars: 4, notes: [
            MIDINote(pitch: 60, startTick: 960, durationTicks: 180)
        ])
        let original = song.current.id
        let transport = MIDITransport()
        let cycle = 960..<1440
        try transport.play(song, cycle: cycle)
        defer { transport.stop() }
        let levels = transport.levels
        func check(_ ids: [UUID], line: UInt = #line) async throws {
            var heard = Set<UUID>()
            for _ in 0..<17 {
                try await Task.sleep(for: .milliseconds(50))
                transport.update()
                XCTAssertTrue(transport.isPlaying)
                XCTAssertTrue(transport.levels === levels)
                XCTAssertTrue((960...1440).contains(transport.tick(bpm: song.bpm)))
                for id in ids where levels.tracks[id, default: StereoPeak()].left > 0.001 { heard.insert(id) }
            }
            XCTAssertEqual(heard, Set(ids), "Silent track positions \(ids.indices.filter { !heard.contains(ids[$0]) })", line: line)
            XCTAssertEqual(Set(levels.tracks.keys), Set(ids), line: line)
        }
        try await check([original])
        var before = song
        song.duplicateTrack(0)
        let duplicate = song.current.id
        song.notes[0].startTick = 1200
        song.notes[0].pitch = 72
        try transport.synchronize(from: before, to: song)
        try await check([original, duplicate])
        before = song
        song.deleteTrack(0)
        song.bpm = 160
        try transport.synchronize(from: before, to: song)
        try await check([duplicate])
        before = song
        song.chords = try XCTUnwrap(ChordBlock.progression("C Am", startingAt: 960, length: 240))
        song.addAccompaniment(.broken)
        let follower = song.current.id
        try transport.synchronize(from: before, to: song)
        try await check([duplicate, follower])
        before = song
        song.deleteTrack(0)
        try transport.synchronize(from: before, to: song)
        try await check([follower])
    }

    @MainActor
    func testJoinAndRemoveLiveAudioKeepsSourceAndMixer() async throws {
        let url = try writeStem(rate: 48000)
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(notes: [MIDINote(pitch: 67, startTick: 0)])
        let transport = MIDITransport()
        try transport.play(song, cycle: 0..<480)
        defer { transport.stop() }
        let levels = transport.levels
        let empty = song
        try song.addStems([AudioStem.read(url, at: 0)])
        let id = song.stems[0].id
        for _ in 0..<2 {
            try transport.synchronize(from: empty, to: song)
            try await Task.sleep(for: .milliseconds(400))
            transport.update()
            XCTAssertGreaterThan(levels.tracks[id]?.left ?? 0, 0.1)
            XCTAssertNotNil(levels.analyze(.track(id), at: .post))
            try transport.synchronize(from: song, to: empty)
            try await Task.sleep(for: .milliseconds(350))
            transport.update()
            XCTAssertTrue(transport.levels === levels)
            XCTAssertTrue(transport.isPlaying)
            XCTAssertNil(levels.tracks[id])
            XCTAssertGreaterThan(levels.tracks[song.current.id]?.left ?? 0, 0.001)
        }
    }

    func testMixerOnsetUsesFirstAudibleSampleAcrossDifferentTapBoundaries() throws {
        let rate = 48_000.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        buffer.frameLength = 1024
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        samples.update(repeating: 0, count: 1024)
        samples[230] = -0.002
        samples[300] = 0.5
        let a = try XCTUnwrap(MixerOnset(buffer, time: AVAudioTime(sampleTime: 1000, atRate: rate), threshold: 0.001))
        samples[230] = 0
        let b = try XCTUnwrap(MixerOnset(buffer, time: AVAudioTime(sampleTime: 930, atRate: rate), threshold: 0.001))
        XCTAssertEqual(try XCTUnwrap(b.interval(since: a)), 0, accuracy: 1e-9)
        let hostA = AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: 1), sampleTime: 0, atRate: rate)
        let hostB = AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: 1.05), sampleTime: 0, atRate: rate)
        let c = try XCTUnwrap(MixerOnset(buffer, time: hostA, threshold: 0.001))
        let d = try XCTUnwrap(MixerOnset(buffer, time: hostB, threshold: 0.001))
        XCTAssertEqual(try XCTUnwrap(d.interval(since: c)), 0.05, accuracy: 1e-6)
    }

    @MainActor
    func testLiveDuplicateAttacksOnOriginalBeatAndCanReplaceLastPart() async throws {
        var song = MIDIComposition(bpm: 120, bars: 3, notes: [
            MIDINote(pitch: 60, startTick: 2640, durationTicks: 120)
        ])
        let original = song
        let transport = MIDITransport()
        try transport.play(song, cycle: 1920..<2880)
        defer { transport.stop() }
        let levels = transport.levels
        levels.armOnsets(threshold: 0.001)
        try await Task.sleep(for: .milliseconds(310))
        song.duplicateTrack(0)
        try transport.synchronize(from: original, to: song)
        var attacks = [UUID: Int]()
        for _ in 0..<66 {
            try await Task.sleep(for: .milliseconds(12))
            transport.update()
            for (id, meter) in levels.tracks where meter.left > 0.001 && attacks[id] == nil {
                attacks[id] = transport.tick(bpm: 120)
            }
        }
        let first = try XCTUnwrap(attacks[original.current.id])
        XCTAssertNotNil(attacks[song.current.id])
        XCTAssertEqual(first, 2640, accuracy: 120)
        // Meter polling still checks the absolute playhead and visibility of both strips.
        // Compare their attacks on the render clock, independent of tap delivery order.
        let reference = try XCTUnwrap(levels.onset(for: original.current.id))
        let duplicate = try XCTUnwrap(levels.onset(for: song.current.id))
        let delta = try XCTUnwrap(duplicate.interval(since: reference))
        let ticksPerSecond = Double(song.bpm * MIDIComposition.ticksPerBeat) / 60
        XCTAssertEqual(delta * ticksPerSecond, 0, accuracy: 45)
        try transport.synchronize(from: song, to: original)
        var blank = original
        blank.deleteTrack(0)
        try transport.synchronize(from: original, to: blank)
        XCTAssertTrue(transport.isPlaying)
        XCTAssertTrue(levels.tracks.isEmpty)
        try transport.synchronize(from: blank, to: original)
        try await Task.sleep(for: .milliseconds(1100))
        transport.update()
        XCTAssertTrue(transport.isPlaying)
        XCTAssertGreaterThan(levels.tracks[original.current.id]?.left ?? 0, 0.001)
    }

    func testScaleQuantizerNearestAcrossEveryKeyAndMIDIBoundary() {
        for root in 0..<12 {
            for scale in PitchScale.allCases {
                let quantizer = ScaleQuantizer(root: root, scale: scale)
                let pitches = (0...127).filter(quantizer.contains)
                for pitch in 0...127 {
                    let target = quantizer.nearest(pitch)
                    XCTAssertTrue(pitches.contains(target))
                    XCTAssertFalse(pitches.contains { abs($0 - pitch) < abs(target - pitch) })
                }
            }
        }
        XCTAssertEqual(ScaleQuantizer().nearest(61), 62)
        XCTAssertEqual(ScaleQuantizer(preferUp: false).nearest(61), 60)
    }

    func testCorrectionsReapplyFromOriginalAndResetIndependentlyAfterSave() throws {
        let original = MIDINote(pitch: 61, startTick: 103, durationTicks: 210, velocity: 71)
        let other = MIDINote(pitch: 66, startTick: 187)
        var song = MIDIComposition(notes: [original, other])
        let selection = QuantizeSelection(notes: [original.id])
        XCTAssertEqual(song.correct(.pitch(ScaleQuantizer()), selection: selection), 1)
        XCTAssertEqual(song.notes[0].pitch, 62)
        song.correct(.pitch(ScaleQuantizer(preferUp: false)), selection: selection)
        XCTAssertEqual(song.notes[0].pitch, 60)
        song.correct(.time(TimeQuantizer(step: 120, strength: 50)), selection: selection)
        XCTAssertEqual(song.notes[0].startTick, 112)
        song.correct(.time(TimeQuantizer(step: 120, swing: 66)), selection: selection)
        XCTAssertEqual(song.notes[0].startTick, 158)
        let midi = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertTrue(midi.notes.contains { $0.pitch == 60 && $0.startTick == 158 && $0.velocity == 71 })
        var loaded = try MIDIProject.read(MIDIProject(song).data()).composition
        loaded.correct(.time(nil), selection: selection)
        XCTAssertEqual(loaded.notes[0].startTick, 103)
        XCTAssertEqual(loaded.notes[0].pitch, 60)
        loaded.correct(.pitch(nil), selection: selection)
        XCTAssertEqual(loaded.notes, [original, other])
        song.notes[0].pitch = 80
        song.notes[0].startTick = 300
        XCTAssertEqual(song.correct(.pitch(nil), selection: selection), 0)
        XCTAssertEqual(song.correct(.time(nil), selection: selection), 0)
    }

    func testQuantizeRestartsSwingAndClosesPartialPairsAtBarLines() {
        let meter = MIDIMeter(7, 8)
        let span = 0...5040
        let straight = TimeQuantizer(step: 480)
        XCTAssertEqual(straight.nearest(1560, within: span, meter: meter), 1680)
        XCTAssertEqual(straight.nearest(1680, within: span, meter: meter), 1680)
        XCTAssertEqual(straight.nearest(1692, within: span, meter: meter), 1680)
        XCTAssertEqual(straight.nearest(2150, within: span, meter: meter), 2160)
        XCTAssertEqual(straight.nearest(1666, within: 1400...1679, meter: meter), 1440)
        XCTAssertEqual(straight.nearest(1666, within: 1500...1679, meter: meter), 1666)
        let swung = TimeQuantizer(step: 320, swing: 65)
        XCTAssertEqual(swung.nearest(1600, within: span, meter: meter), 1680)
        XCTAssertEqual(swung.nearest(2080, within: span, meter: meter), 2096)
        XCTAssertEqual(swung.nearest(400, within: span), 416)
        XCTAssertEqual(swung.nearest(2320, within: span), 2336)
        XCTAssertEqual(straight.nearest(113, within: span, meter: MIDIMeter(1, 16)), 120)
    }

    func testMeterCorrectionRespectsSelectionAndRestoresOriginalTiming() {
        let original = [MIDINote(pitch: 60, startTick: 1664, durationTicks: 30),
                        MIDINote(pitch: 64, startTick: 1710, durationTicks: 100),
                        MIDINote(pitch: 67, startTick: 1930, durationTicks: 100)]
        var song = MIDIComposition(bars: 2, notes: original, meter: MIDIMeter(7, 8))
        let selection = QuantizeSelection(time: 1680..<1940)
        let partial = TimeQuantizer(step: 240, strength: 50, swing: 60)
        XCTAssertEqual(song.correct(.time(partial), selection: selection), 2)
        XCTAssertEqual(song.notes.map(\.startTick), [1664, 1695, 1805])
        XCTAssertEqual(song.correct(.time(nil), selection: selection), 2)
        XCTAssertEqual(song.notes, original)
    }

    func testCorrectionsRespectLoopIterationAndSelectedLanes() throws {
        var song = MIDIComposition(bars: 3, notes: [MIDINote(pitch: 61, startTick: 38)])
        let id = song.current.regions[0].id
        song.current.setLoop(id, until: 5760, limit: 3)
        let selection = QuantizeSelection(time: 1920..<3840)
        let before = song
        XCTAssertEqual(song.correct(.pitch(nil), selection: selection), 0)
        XCTAssertEqual(song, before)
        XCTAssertEqual(song.correct(.pitch(ScaleQuantizer()), selection: selection), 1)
        XCTAssertEqual(song.notes.map(\.pitch), [61, 62, 61])
        XCTAssertEqual(song.notes.map(\.startTick), [38, 1958, 3878])
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 63, startTick: 39)]))
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 37, startTick: 39)], drums: true))
        let lanes = QuantizeSelection(regions: Set(song.tracks.dropFirst().map {
            RegionKey(track: $0.id, region: $0.regions[0].id)
        }))
        XCTAssertEqual(song.correct(.pitch(ScaleQuantizer()), selection: lanes), 1)
        XCTAssertEqual(song.tracks[1].notes[0].pitch, 64)
        XCTAssertEqual(song.tracks[2].notes[0].pitch, 37)
        XCTAssertEqual(song.correct(.time(TimeQuantizer(step: 120)), selection: lanes), 2)
        XCTAssertEqual(song.notes[0].startTick, 38)
        XCTAssertEqual(song.tracks[2].notes[0].startTick, 0)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testRestoreTimingInsideOneRepeatUsesRelativeOriginalTick() throws {
        var song = MIDIComposition(bars: 3, notes: [MIDINote(pitch: 65, startTick: 38)])
        let id = song.current.regions[0].id
        song.current.setLoop(id, until: 5760, limit: 3)
        let region = QuantizeSelection(regions: [RegionKey(track: song.current.id, region: id)])
        XCTAssertEqual(song.correct(.time(TimeQuantizer(step: 120)), selection: region), 1)
        XCTAssertEqual(song.current.playbackNotes.map(\.startTick), [0, 1920, 3840])
        XCTAssertEqual(song.correct(.time(nil), selection: QuantizeSelection(time: 1920..<3840)), 1)
        XCTAssertEqual(song.notes.map(\.startTick), [0, 1958, 3840])
        XCTAssertEqual(song.notes.map(\.originalTick), [38, nil, 3878])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    @MainActor
    func testKeyChangesRoundTripAndRebaseSelection() throws {
        var song = MIDIComposition(bars: 4, notes: [MIDINote(pitch: 60, startTick: 0, durationTicks: 5760)])
        song.current.name = "Piano"
        let flat = MIDIKeySignature(fifths: -3, minor: false)
        let sharp = MIDIKeySignature(fifths: 3, minor: true)
        XCTAssertEqual(flat.name, "E♭ Major")
        XCTAssertEqual(sharp.name, "F♯ Minor")
        song.setKey(flat, at: 0)
        let single = song.midiData()
        XCTAssertNotNil(single.range(of: Data([0xff, 0x59, 2, 253, 0])))
        XCTAssertEqual(try MIDIComposition.readMIDI(single).keyChanges, song.keyChanges)
        song.setKey(sharp, at: 1920)
        song.setKey(flat, at: 3840)
        XCTAssertEqual(song.requiredBars(at: 120), 3)
        let loaded = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(loaded.keyChanges, song.keyChanges)
        XCTAssertEqual(loaded.current.name, "Piano")
        song.duplicateTrack(0)
        XCTAssertEqual(try MIDIComposition.readMIDI(song.midiData()).keyChanges, song.keyChanges)
        let cut = try XCTUnwrap(song.excerpt(in: 960..<3840))
        XCTAssertEqual(try MIDIComposition.readMIDI(cut.midiData(endTick: 2880)).keyChanges,
                       [KeyChange(tick: 0, key: flat), KeyChange(tick: 960, key: sharp)])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        var invalid = song
        invalid.keyChanges[0].tick = 1920
        XCTAssertThrowsError(try MIDIProject(invalid).data())
        let workspace = MIDIWorkspace(MIDIComposition())
        let undo = UndoManager()
        undo.groupsByEvent = false
        workspace.undoManager = undo
        undo.beginUndoGrouping()
        workspace.composition.setKey(sharp, at: 0)
        undo.endUndoGrouping()
        XCTAssertTrue(MIDIProjectSession().hasChanges(workspace.composition))
        undo.undo()
        XCTAssertNil(workspace.composition.key(at: 0))
    }

    func testKeyMetadataRespectsRunningStatusAndDivision() {
        let body: [UInt8] = [0, 0x90, 60, 90, 10, 62, 80, 0, 0xff, 1, 5, 0xff, 0x59, 2, 3, 1,
                             0, 0xff, 0x59, 2, 9, 1, 0x87, 0x36, 0xff, 0x59, 2, 0xfe, 1, 0, 0xff, 47, 0]
        let header: [UInt8] = [77,84,104,100,0,0,0,6,0,0,0,1,3,192,77,84,114,107,0,0,0,UInt8(body.count)]
        XCTAssertEqual(Data(header + body).midiKeys(), [KeyChange(tick: 480, key: MIDIKeySignature(fifths: -2, minor: true))])
        XCTAssertTrue(Data(header + body.dropLast(7)).midiKeys().isEmpty)
    }

    func testKeyEstimatesUsePitchedMaterialAndCadenceAcrossAllRoots() throws {
        var song = MIDIComposition()
        song.current.drums = true
        song.notes = [36, 38, 40, 42].map { MIDINote(pitch: $0, startTick: 0) }
        XCTAssertTrue(song.keyEstimates.isEmpty)
        for minor in [false, true] {
            let blocks = try XCTUnwrap(ChordBlock.progression(minor ? "Am Dm Em Am" : "C F G C", startingAt: 0, length: 480))
            song.tracks = [song.current]
            song.chords = blocks
            XCTAssertEqual(song.keyEstimates.first?.key.minor, minor)
            for offset in 0..<12 {
                var track = song.chordInstrument(blocks)
                for i in track.notes.indices { track.notes[i].pitch += offset }
                song.tracks = [song.current, track]
                let estimates = song.keyEstimates
                XCTAssertEqual(estimates.count, 24)
                XCTAssertEqual(estimates.first?.key.root, ((minor ? 9 : 0) + offset) % 12)
                XCTAssertEqual(estimates.first?.key.minor, minor)
                XCTAssertEqual(estimates.first?.coverage ?? 0, 1, accuracy: 0.001)
            }
        }
    }
}

extension MIDICompositionTests {
    private func harmonyFixture(_ chords: [[Int]], rate: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = UInt32(rate / 2)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for chord in chords {
            for i in 0..<Int(frames) {
                var sample = 0.0
                for pitch in chord {
                    let hz = 440 * pow(2, Double(pitch - 69) / 12)
                    let phase = 2 * Double.pi * hz * Double(i) / rate
                    sample += 0.13 * sin(phase) + 0.04 * sin(3 * phase)
                }
                channels[0][i] = Float(sample)
                channels[1][i] = -Float(sample)
            }
            try file.write(from: buffer)
        }
        return url
    }

    func testAudioHarmonyRespectsTrimsGapsPhaseAndOffsets() throws {
        for rate in [44100.0, 48000, 96000] {
            let url = try harmonyFixture([[62,66,69], [60,64,67], [60,64,67], [], [65,69,72],
                                          [55,59,62,65], [60,64,67], [62,66,69]], rate: rate)
            defer { try? FileManager.default.removeItem(at: url) }
            let stem = try AudioStem.read(url, at: 0)
            let region = AudioRegion(startTick: 2017, firstFrame: Int64(rate / 2), endFrame: Int64(rate * 3.5))
            let result = try AudioHarmony.analyze(stem, region: region, bpm: 120)
            XCTAssertEqual(result.chords.map(\.chord.name), ["C", "F", "G7", "C"])
            XCTAssertEqual(result.chords.map(\.startTick), [2017, 3457, 3937, 4417])
            XCTAssertEqual(result.chords.map(\.durationTicks), [960, 480, 480, 480])
            XCTAssertEqual(result.keys.first?.key.name, "C Major")
            XCTAssertEqual(try stem.open().length, Int64(rate * 4))
        }
    }

    func testAudioHarmonyRejectsSingleNotesAndSilence() throws {
        let url = try harmonyFixture([[], [60], [60], []], rate: 44100)
        defer { try? FileManager.default.removeItem(at: url) }
        let stem = try AudioStem.read(url, at: 960)
        let result = try AudioHarmony.analyze(stem, region: stem.regions[0], bpm: 120)
        XCTAssertTrue(result.chords.isEmpty)
        XCTAssertTrue(result.keys.isEmpty)
    }

    func testAudioHarmonyFindsChordsInBouncedPiano() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        var song = MIDIComposition(bars: 2)
        let blocks = try XCTUnwrap(ChordBlock.progression("C Am F G", startingAt: 0, length: 960))
        song.current = song.chordInstrument(blocks)
        try MIDITransport.renderWAV(song, to: url)
        let stem = try AudioStem.read(url, at: 0)
        let result = try AudioHarmony.analyze(stem, region: stem.regions[0], bpm: 120)
        XCTAssertEqual(result.chords.map(\.chord.name), ["C", "Am", "F", "G"])
        let names = blocks.map { block in result.chords.first { $0.ticks.contains(block.startTick + 360) }?.chord.name }
        XCTAssertEqual(names, ["C", "Am", "F", "G"], "\(result.chords.map { ($0.startTick, $0.chord.name) })")
    }
}

extension MIDICompositionTests {
    func testTrimAcrossChordsAndRepeatedPitches() throws {
        let low = MIDINote(pitch: 60, startTick: 0, durationTicks: 800)
        let high = MIDINote(pitch: 67, startTick: 0, durationTicks: 60)
        let middle = MIDINote(pitch: 62, startTick: 240, durationTicks: 60)
        let last = MIDINote(pitch: 60, startTick: 480, durationTicks: 280)
        let song = MIDIComposition(bars: 2, notes: [last, high, low, middle])
        let selection = QuantizeSelection(notes: [low.id, high.id, last.id])
        var edited = song
        XCTAssertEqual(edited.correct(.trim(.removeOverlap(.following)), selection: selection), 1)
        XCTAssertEqual(edited.notes.map(\.durationTicks), [280, 60, 232, 60])
        edited = song
        XCTAssertEqual(edited.correct(.trim(.removeOverlap(.repeated)), selection: selection), 1)
        XCTAssertEqual(edited.notes.map(\.durationTicks), [280, 60, 472, 60])
        XCTAssertEqual(edited.correct(.trim(.legato(.selected, offset: 4)), selection: selection), 2)
        XCTAssertEqual(edited.notes.map(\.durationTicks), [280, 484, 484, 60])
        XCTAssertEqual(edited.correct(.trim(.legato(.following, offset: -8)), selection: selection), 2)
        XCTAssertEqual(edited.notes.map(\.durationTicks), [280, 232, 232, 60])
        XCTAssertEqual(edited.notes.map(\.id), song.notes.map(\.id))
        let midi = try MIDIComposition.readMIDI(edited.midiData())
        XCTAssertEqual(midi.notes.map(\.durationTicks).sorted(), [60, 232, 232, 280])
    }

    func testTrimPlayheadAndSingleLoopPass() throws {
        var song = MIDIComposition(bars: 3, notes: [MIDINote(pitch: 60, startTick: 0)])
        song.current.setLoop(song.current.id, until: 5760, limit: 3)
        let selection = QuantizeSelection(time: 1920..<2880)
        let original = song
        XCTAssertEqual(song.correct(.trim(.endAt(1920)), selection: selection), 0)
        XCTAssertEqual(song, original)
        XCTAssertEqual(song.correct(.trim(.startAt(2040)), selection: selection), 1)
        XCTAssertEqual(song.notes.map(\.durationTicks), [480, 360, 480])
        XCTAssertEqual(song.notes.map(\.startTick), [0, 2040, 3840])
        XCTAssertEqual(song.correct(.trim(.length(1920)), selection: selection), 1)
        XCTAssertEqual(song.notes.map(\.durationTicks), [480, 840, 480])
        XCTAssertEqual(song.correct(.trim(.nudge(-960)), selection: selection), 1)
        XCTAssertEqual(song.notes[1].durationTicks, 1)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testResizeSelectionFromBothEdges() {
        let a = MIDINote(pitch: 60, startTick: 120, durationTicks: 240)
        let b = MIDINote(pitch: 64, startTick: 240, durationTicks: 480)
        let originals = [a.id: a, b.id: b]
        var song = MIDIComposition(bars: 1, notes: [a, b])
        song.resizeNotes(originals, anchor: a.id, edge: .start, mode: .relative, ticks: -600)
        XCTAssertEqual(song.notes.map(\.startTick), [0, 120])
        XCTAssertEqual(song.notes.map(\.durationTicks), [360, 600])
        song.resizeNotes(originals, anchor: b.id, edge: .end, mode: .align, ticks: 120)
        XCTAssertEqual(song.notes.map { $0.startTick + $0.durationTicks }, [840, 840])
        song.resizeNotes(originals, anchor: a.id, edge: .end, mode: .equal, ticks: 120)
        XCTAssertEqual(song.notes.map(\.durationTicks), [360, 360])
        song.resizeNotes(originals, anchor: a.id, edge: .start, mode: .equal, ticks: 120)
        XCTAssertEqual(song.notes.map(\.startTick), [240, 600])
        XCTAssertEqual(song.notes.map(\.durationTicks), [120, 120])
    }
}

extension MIDICompositionTests {
    func testOuterVoicesKeepSingleNotesAndRespectTimingAndRegionBoundaries() {
        let bass = MIDINote(pitch: 48, startTick: 0)
        let inner = MIDINote(pitch: 60, startTick: 10)
        let high = MIDINote(pitch: 64, startTick: 20)
        let solo = MIDINote(pitch: 57, startTick: 40, durationTicks: 4)
        let next = MIDINote(pitch: 60, startTick: 50)
        let part = MIDITrack(notes: [high, solo, next, bass, inner])
        let rolled = MIDIVoices(part.notes, tolerance: 30)
        XCTAssertEqual(rolled.outside(highest: true), [high.id, solo.id, next.id])
        XCTAssertEqual(rolled.outside(highest: false), [bass.id, solo.id, next.id])
        XCTAssertEqual(MIDIVoices(part.notes).chords.count, 5)
        var split = part
        split.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 20), MIDIRegion(startTick: 20, durationTicks: 1900)]
        let blocks = split.voices(part.notes, tolerance: 30)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks.first?.outside(highest: true), [inner.id])
        XCTAssertEqual(split.noteScope(time: 10..<40, regions: []).map(\.id), [high.id, inner.id])
        let keys = Set([RegionKey(track: split.id, region: split.regions[0].id)])
        XCTAssertEqual(split.noteScope(time: nil, regions: keys).map(\.id), [bass.id, inner.id])
    }

    func testVoiceSplitLoopRoundTripAndExport() throws {
        let notes = [MIDINote(pitch: 60, startTick: 0), MIDINote(pitch: 67, startTick: 0),
                     MIDINote(pitch: 59, startTick: 480), MIDINote(pitch: 72, startTick: 480)]
        var song = MIDIComposition(bars: 4, notes: notes)
        let original = song.current.id
        song.current.setLoop(original, until: 5760, limit: 4)
        let keys = song.separate([original: Set(notes.map(\.id))], by: .voice)
        XCTAssertEqual(keys.count, 2)
        XCTAssertEqual(song.current.id, original)
        XCTAssertEqual(song.tracks.map { $0.notes.map(\.pitch) }, [[67, 72], [60, 59]])
        XCTAssertEqual(song.tracks.map { $0.playbackNotes.count }, [6, 6])
        XCTAssertEqual(Set(song.tracks.flatMap(\.notes).map(\.id)), Set(notes.map(\.id)))
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        let exported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(exported.tracks.map { $0.notes.map(\.pitch) }, [[67, 72, 67, 72, 67, 72], [60, 59, 60, 59, 60, 59]])
    }

    func testPitchSplitAndMovePreserveTimingAndTrackSettings() throws {
        let a = MIDINote(pitch: 36, startTick: 1920, durationTicks: 65, velocity: 77)
        let b = MIDINote(pitch: 38, startTick: 2160, durationTicks: 120, velocity: 98)
        let c = MIDINote(pitch: 36, startTick: 2400, durationTicks: 80)
        var song = MIDIComposition(bars: 4, notes: [a, b, c])
        song.current.drums = true
        song.current.pan = -0.4
        let part = song.current
        var copy = song
        XCTAssertEqual(copy.separate([part.id: [b.id]], by: .copy).count, 1)
        XCTAssertEqual(copy.tracks[0], part)
        XCTAssertNotEqual(copy.notes[0].id, b.id)
        XCTAssertEqual(copy.notes[0].startTick, b.startTick)
        XCTAssertEqual(copy.notes[0].velocity, b.velocity)
        XCTAssertEqual(song.separate([part.id: [a.id, b.id, c.id]], by: .pitch).count, 2)
        XCTAssertEqual(song.tracks.map(\.notes), [[a, c], [b]])
        XCTAssertTrue(song.tracks.allSatisfy { $0.drums && $0.pan == -0.4 })
        XCTAssertEqual(song.separate([part.id: [c.id]], by: .move).count, 1)
        XCTAssertEqual(song.tracks.map(\.notes), [[a], [c], [b]])
        XCTAssertEqual(song.active, 1)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }
}

extension MIDICompositionTests {
    func testSeparatingOneChordRemovesOnlyItsVacatedRegion() throws {
        let low = MIDINote(pitch: 43, startTick: 1920)
        let high = MIDINote(pitch: 55, startTick: 1920)
        let tail = MIDINote(pitch: 60, startTick: 3840)
        var song = MIDIComposition(bars: 3, notes: [low, high, tail])
        let layout = (0..<3).map { MIDIRegion(start: $0, bars: 1) }
        song.current.regionLayout = layout
        let keys = song.separate([song.current.id: [low.id, high.id]], by: .voice)
        XCTAssertEqual(keys.count, 2)
        XCTAssertEqual(song.tracks[0].regions, [layout[0], layout[2]])
        XCTAssertEqual(song.tracks[0].notes, [tail])
        XCTAssertEqual(song.tracks.dropFirst().map { $0.regions.map(\.ticks) }, [[1920..<3840], [1920..<3840]])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }
}

extension MIDICompositionTests {
    func testRollLayersFilterRegionsAndPrioritizeActiveTrack() {
        let first = MIDINote(pitch: 60, startTick: 0)
        let later = MIDINote(pitch: 72, startTick: 3840)
        var song = MIDIComposition(bars: 4, notes: [first, later])
        let a = MIDIRegion(start: 0, bars: 1)
        let b = MIDIRegion(start: 2, bars: 1)
        song.current.regionLayout = [a, b]
        song.current.setLoop(a.id, until: 3840, limit: 4)
        let other = MIDITrack(notes: [MIDINote(pitch: 60, startTick: 0)])
        song.tracks.append(other)
        let scope = RollScope.regions([RegionKey(track: song.current.id, region: a.id),
                                       RegionKey(track: other.id, region: other.regions[0].id)])
        let layers = scope.layers(in: song)
        XCTAssertEqual(layers.map(\.index), [1, 0])
        XCTAssertEqual(layers.last?.notes, [first])
        XCTAssertEqual(layers.last?.repeats().map(\.startTick), [1920])
        XCTAssertEqual(RollScope.track.layers(in: song).count, 1)
        song.active = 1
        XCTAssertEqual(scope.layers(in: song).map(\.index), [0, 1])
        XCTAssertEqual(RollScope.project.layers(in: song).flatMap(\.notes).count, 3)
    }

    func testRollGroupTransformsAndTrackPreservingMIDI() throws {
        let a = MIDINote(pitch: 60, startTick: 120, durationTicks: 240)
        let b = MIDINote(pitch: 126, startTick: 480, durationTicks: 360)
        let keep = MIDINote(pitch: 48, startTick: 120)
        var song = MIDIComposition(bars: 2, notes: [a, keep])
        song.tracks.append(MIDITrack(notes: [b], program: 24))
        let ids: Set<UUID> = [a.id, b.id]
        let before = song
        XCTAssertFalse(song.transposeRoll(ids, by: 2))
        XCTAssertEqual(song, before)
        let originals = [a.id: a, b.id: b]
        song.dragNotes(originals, ticks: -480, semitones: 12, pitchRange: 0...127, resizing: false, across: true)
        XCTAssertEqual(song.tracks.map { $0.notes[0].startTick }, [0, 360])
        XCTAssertEqual(song.tracks.map { $0.notes[0].pitch }, [61, 127])
        song.resizeNotes(originals, anchor: b.id, edge: .end, mode: .align, ticks: 120, across: true)
        XCTAssertEqual(song.tracks.map { $0.notes[0].durationTicks }, [840, 480])
        XCTAssertEqual(song.correct(.trim(.length(240)), selection: QuantizeSelection(notes: ids), across: true), 2)
        XCTAssertEqual(song.notes[1], keep)
        let selection = try XCTUnwrap(RollNotes(song, ids: ids))
        let excerpt = try XCTUnwrap(selection.excerpt(in: song))
        let loaded = try MIDIComposition.readMIDI(excerpt.midiData(endTick: selection.ticks.count))
        XCTAssertEqual(loaded.tracks.map(\.program), [0, 24])
        XCTAssertEqual(loaded.tracks.flatMap(\.notes).map(\.startTick), [0, 360])
        XCTAssertEqual(loaded.tracks.flatMap(\.notes).map(\.durationTicks), [240, 240])
        let copies = try XCTUnwrap(selection.paste(into: &song, at: 3840))
        XCTAssertTrue(copies.isDisjoint(with: ids))
        XCTAssertEqual(song.tracks.map { $0.notes.last?.startTick }, [3840, 4200])
        XCTAssertEqual(song.bars, 3)
        song.editRollNotes(across: true) { ids.contains($0.id) ? nil : $0 }
        XCTAssertEqual(song.tracks.map { $0.notes.count }, [2, 1])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }
}

extension MIDICompositionTests {
    func testVelocityGesturePreservesIncomingNotesAndTrackChanges() throws {
        let a = MIDINote(pitch: 60, startTick: 480, velocity: 51)
        let b = MIDINote(pitch: 64, startTick: 960, velocity: 82)
        var song = MIDIComposition(notes: [a, b])
        let edit = try XCTUnwrap(MIDIVelocityEdit(song, scope: .track, selection: nil))
        let incoming = MIDINote(pitch: 72, startTick: 0, velocity: 110)
        song.current.muted = true
        song.notes = [incoming, a]
        song.notes[1].durationTicks = 120
        edit.adjust(&song, to: 70, equal: false)
        XCTAssertEqual(song.notes.map(\.velocity), [110, 70])
        let start = VelocityPoint(tick: 0, velocity: 5)
        edit.draw(&song, from: start, to: .init(tick: 480, velocity: 100), tolerance: 0, ramp: true)
        XCTAssertEqual(song.notes.map(\.velocity), [110, 100])
        edit.draw(&song, from: start, to: start, tolerance: 0, ramp: true)
        XCTAssertEqual(song.notes.map(\.velocity), [110, 51])
        XCTAssertEqual(song.notes[1].durationTicks, 120)
        XCTAssertTrue(song.current.muted)
    }

    func testVelocityLayersLimitRampToVisibleNotesAndExport() throws {
        let a = MIDINote(pitch: 60, startTick: 0, velocity: 25)
        let b = MIDINote(pitch: 65, startTick: 480, velocity: 95)
        let c = MIDINote(pitch: 72, startTick: 1920, velocity: 70)
        var song = MIDIComposition(bars: 3, notes: [a, c])
        song.current.regionLayout = [MIDIRegion(start: 0, bars: 1), MIDIRegion(start: 1, bars: 1)]
        song.tracks.append(MIDITrack(notes: [b], program: 24))
        song.tracks.append(MIDITrack(notes: [MIDINote(pitch: 64, startTick: 480, velocity: 75)]))
        let keys = Set(song.tracks.prefix(2).map { RegionKey(track: $0.id, region: $0.regions[0].id) })
        let edit = try XCTUnwrap(MIDIVelocityEdit(song, scope: .regions(keys), selection: nil))
        let start = VelocityPoint(tick: 0, velocity: 20)
        edit.draw(&song, from: start, to: VelocityPoint(tick: 1920, velocity: 120), tolerance: 0, ramp: true)
        XCTAssertEqual(song.tracks.flatMap(\.notes).map(\.velocity), [20, 70, 45, 75])
        edit.draw(&song, from: start, to: VelocityPoint(tick: 240, velocity: 120), tolerance: 0, ramp: true)
        XCTAssertEqual(song.tracks[1].notes[0], b)
        edit.draw(&song, from: VelocityPoint(tick: 480, velocity: 114), to: start, tolerance: 0, ramp: false)
        let midi = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(midi.tracks.flatMap(\.notes).map(\.velocity), [20, 70, 114, 75])
    }

    @MainActor
    func testVelocityGroupRelativeClampEqualAndUndo() throws {
        let a = MIDINote(pitch: 60, startTick: 0, velocity: 45)
        let b = MIDINote(pitch: 67, startTick: 0, velocity: 105)
        let c = MIDINote(pitch: 63, startTick: 0, velocity: 90)
        var song = MIDIComposition(notes: [a, c])
        song.tracks.append(MIDITrack(notes: [b], program: 24))
        XCTAssertNil(MIDIVelocityEdit(song, scope: .project, selection: []))
        let edit = try XCTUnwrap(MIDIVelocityEdit(song, scope: .project, selection: [a.id, b.id], anchor: a.id))
        XCTAssertEqual(edit.range, 45...105)
        let workspace = MIDIWorkspace(song)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        workspace.editing(true)
        edit.adjust(&workspace.composition, to: 98, equal: false)
        XCTAssertEqual(workspace.composition.tracks.flatMap(\.notes).map(\.velocity), [98, 90, 127])
        edit.adjust(&workspace.composition, to: 50, equal: false)
        XCTAssertEqual(workspace.composition.tracks.flatMap(\.notes).map(\.velocity), [50, 90, 110])
        edit.adjust(&workspace.composition, to: 0, equal: true)
        XCTAssertEqual(workspace.composition.tracks.flatMap(\.notes).map(\.velocity), [1, 90, 1])
        workspace.editing(false)
        manager.endUndoGrouping()
        manager.undo()
        XCTAssertEqual(workspace.composition, song)
        manager.redo()
        XCTAssertEqual(workspace.composition.tracks[1].notes.first?.velocity, 1)
    }
}

extension MIDICompositionTests {
    func testBrushInterpolatesBothDirectionsAndLocksPitch() throws {
        var song = MIDIComposition(bars: 2, notes: [])
        var brush = try XCTUnwrap(MIDIBrush(song, scope: .track, tick: 490, pitch: 60,
                                            timing: .init(step: 120), scale: .init(), pattern: nil))
        brush.paint(&song, tick: 0, pitch: 64, shift: false)
        XCTAssertEqual(song.notes.map(\.startTick), [480, 360, 240, 120, 0])
        XCTAssertEqual(song.notes.map(\.pitch), [60, 62, 62, 64, 64])
        brush.paint(&song, tick: 600, pitch: 75, shift: true)
        brush.paint(&song, tick: 960, pitch: 80, shift: false)
        XCTAssertEqual(song.notes.suffix(4).map(\.pitch), [60, 60, 60, 60])
        XCTAssertEqual(brush.ids.count, 9)
        XCTAssertEqual(Set(song.notes.map(\.startTick)).count, 9)
        let midi = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(midi.notes.count, 9)
        XCTAssertEqual(midi.notes.map(\.durationTicks), Array(repeating: 120, count: 9))
    }

    func testBrushPatternKeepsChordsRestsAndDynamicsInSelectedRegion() throws {
        let pattern = try XCTUnwrap(MIDIBrushPattern([
            MIDINote(pitch: 67, startTick: 120, durationTicks: 120, velocity: 72),
            MIDINote(pitch: 60, startTick: 120, durationTicks: 240, velocity: 90),
            MIDINote(pitch: 64, startTick: 360, durationTicks: 120, velocity: 65)
        ], step: 120))
        var song = MIDIComposition(bars: 2, notes: [])
        let block = MIDIRegion(startTick: 480, durationTicks: 410)
        song.current.regionLayout = [block]
        let scope = RollScope.regions([RegionKey(track: song.current.id, region: block.id)])
        let grid = TimeQuantizer(step: 60)
        XCTAssertNil(MIDIBrush(song, scope: scope, tick: 0, pitch: 72, timing: grid, scale: nil, pattern: pattern))
        var brush = try XCTUnwrap(MIDIBrush(song, scope: scope, tick: 480, pitch: 72,
                                            timing: grid, scale: nil, pattern: pattern))
        brush.paint(&song, tick: 1200, pitch: 72, shift: false)
        XCTAssertEqual(song.notes.map(\.startTick), [480, 480, 600, 660, 660, 780, 840, 840])
        XCTAssertEqual(song.notes.prefix(3).map(\.pitch), [79, 72, 76])
        XCTAssertEqual(song.notes.prefix(3).map(\.velocity), [72, 90, 65])
        XCTAssertEqual(song.notes.map(\.durationTicks), [60, 120, 60, 60, 120, 60, 50, 50])
        XCTAssertEqual(song.current.regions, [block])
    }

    func testBrushDrumSwingAndExistingNotes() throws {
        let hit = MIDINote(pitch: 37, startTick: 0, durationTicks: 100, velocity: 115)
        var song = MIDIComposition(notes: [hit])
        song.current.drums = true
        var brush = try XCTUnwrap(MIDIBrush(song, scope: .track, tick: 0, pitch: 37,
                                            timing: .init(step: 120, swing: 60), scale: .init(), pattern: nil))
        brush.paint(&song, tick: 360, pitch: 37, shift: false)
        XCTAssertEqual(song.notes.first, hit)
        XCTAssertEqual(song.notes.map(\.startTick), [0, 144, 240, 384])
        XCTAssertEqual(song.notes.map(\.durationTicks), [100, 96, 144, 96])
        XCTAssertEqual(song.notes.map(\.pitch), [37, 37, 37, 37])
        XCTAssertFalse(brush.ids.contains(hit.id))
    }
}

extension MIDICompositionTests {
    func testSpliceLayersAndMIDIRoundTrip() throws {
        let a = MIDINote(pitch: 60, startTick: 0, durationTicks: 510, velocity: 57)
        let b = MIDINote(pitch: 67, startTick: 120, velocity: 92)
        let c = MIDINote(pitch: 60, startTick: 0, velocity: 75)
        var song = MIDIComposition(notes: [a, b])
        song.tracks.append(MIDITrack(notes: [c], program: 24))
        let before = song
        let ids: Set = [a.id, b.id, c.id]
        let split = NoteSplice.split(at: 240)
        let selection = try XCTUnwrap(split.apply(to: &song, scope: .project, ids: ids))
        XCTAssertEqual(selection.count, 6)
        XCTAssertEqual(song.tracks.flatMap(\.notes).map(\.durationTicks), [240, 120, 270, 360, 240, 240])
        XCTAssertNil(split.apply(to: &song, scope: .project, ids: selection))
        let midi = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(midi.tracks.map { $0.notes.map(\.velocity).sorted() }, [[57, 57, 92, 92], [75, 75]])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        XCTAssertEqual(NoteSplice.join.apply(to: &song, scope: .project, ids: selection), ids)
        XCTAssertEqual(song, before)
    }

    func testSpliceRepeatsAndRemainder() throws {
        let note = MIDINote(pitch: 60, startTick: 60, durationTicks: 370)
        var song = MIDIComposition(bars: 3, notes: [note])
        song.current.setLoop(song.current.id, until: 5760, limit: 3)
        let original = song
        let ids = try XCTUnwrap(NoteSplice.divide(every: 120).apply(to: &song, scope: .track, ids: [note.id]))
        XCTAssertEqual(ids.count, 4)
        XCTAssertEqual(song.notes.map(\.durationTicks), [120, 120, 120, 10])
        XCTAssertEqual(song.current.playbackNotes.count, 12)
        XCTAssertEqual(song.current.regions, original.current.regions)
        XCTAssertEqual(NoteSplice.join.apply(to: &song, scope: .track, ids: ids), [note.id])
        XCTAssertEqual(song, original)
    }

    func testSpliceKeepsUnselectedAttacksAndRegionBoundaries() throws {
        let notes = [0, 240, 480, 720, 960, 1200].map { MIDINote(pitch: 60, startTick: $0, durationTicks: 120) }
        var song = MIDIComposition(notes: notes)
        let block = MIDIRegion(startTick: 0, durationTicks: 960)
        song.current.regionLayout = [block, MIDIRegion(startTick: 960, durationTicks: 960)]
        let ids = Set(notes.map(\.id)).subtracting([notes[1].id])
        let scope = RollScope.regions([RegionKey(track: song.current.id, region: block.id)])
        let joined = try XCTUnwrap(NoteSplice.join.apply(to: &song, scope: scope, ids: ids))
        XCTAssertEqual(joined, [notes[0].id, notes[2].id])
        XCTAssertEqual(song.notes.map(\.durationTicks), [120, 120, 360, 120, 120])
        XCTAssertEqual(song.notes[1], notes[1])
        XCTAssertNil(NoteSplice.join.apply(to: &song, scope: .track, ids: [notes[2].id, notes[4].id]))
    }
}

extension MIDICompositionTests {
    func testSpliceQuantizesIntervalRelativeToOffGridAttack() throws {
        let note = MIDINote(pitch: 65, startTick: 119, durationTicks: 361)
        var song = MIDIComposition(notes: [note])
        XCTAssertEqual(NoteSplice.cutTick(120, anchor: note, step: 120, repeating: false), 120)
        XCTAssertEqual(NoteSplice.cutTick(120, anchor: note, step: 120, repeating: true), 119)
        let odd = MIDIMeter(7, 8)
        XCTAssertEqual(NoteSplice.cutTick(1590, anchor: note, step: 480, repeating: false, meter: odd), 1680)
        XCTAssertEqual(NoteSplice.cutTick(1681, anchor: note, step: 480, repeating: false, meter: odd), 1680)
        XCTAssertEqual(NoteSplice.cutTick(1681, anchor: note, step: 480, repeating: true, meter: odd), 1559)
        let cut = NoteSplice.cutTick(240, anchor: note, step: 120, repeating: true)
        XCTAssertEqual(cut, 239)
        let divide = NoteSplice.divide(every: cut - note.startTick)
        let ids = try XCTUnwrap(divide.apply(to: &song, scope: .track, ids: [note.id]))
        XCTAssertEqual(song.notes.map(\.startTick), [119, 239, 359, 479])
        XCTAssertEqual(song.notes.map(\.durationTicks), [120, 120, 120, 1])
        XCTAssertEqual(NoteSplice.join.apply(to: &song, scope: .track, ids: ids), [note.id])
        XCTAssertEqual(song.notes, [note])
    }

    func testSpliceDivisionLimitIsAtomicAndAccountsForLoopTail() {
        let small = MIDINote(pitch: 60, startTick: 0, durationTicks: 2)
        let looped = MIDINote(pitch: 67, startTick: 2, durationTicks: 3)
        var song = MIDIComposition(bars: 400, notes: [small])
        let cycles = NoteSplice.divisionLimit / 2
        var block = MIDIRegion(startTick: 0, durationTicks: cycles * 5 + 3)
        block.loopPeriod = 5
        song.tracks.append(MIDITrack(notes: [looped], regionLayout: [block]))
        let ids: Set = [small.id, looped.id]
        let divide = NoteSplice.divide(every: 1)
        XCTAssertFalse(divide.exceedsDivisionLimit(in: song, scope: .track, ids: ids))
        XCTAssertFalse(divide.exceedsDivisionLimit(in: song, scope: .project, ids: [looped.id]))
        let original = song
        XCTAssertNil(divide.apply(to: &song, scope: .project, ids: ids))
        XCTAssertEqual(song, original)
        song.tracks[1].regionLayout?[0].durationTicks += 1
        XCTAssertTrue(divide.exceedsDivisionLimit(in: song, scope: .project, ids: [looped.id]))
    }

    func testSpliceDoesNotExtendAnAttackPastRegionBoundary() {
        let a = MIDINote(pitch: 60, startTick: 0, durationTicks: 120)
        let b = MIDINote(pitch: 60, startTick: 240, durationTicks: 300)
        var song = MIDIComposition(notes: [a, b])
        song.current.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 480),
                                     MIDIRegion(startTick: 480, durationTicks: 480)]
        let original = song
        XCTAssertNil(NoteSplice.join.apply(to: &song, scope: .track, ids: [a.id, b.id]))
        XCTAssertNil(NoteSplice.split(at: 300).apply(to: &song, scope: .track, ids: [a.id, b.id]))
        XCTAssertEqual(song, original)
    }
}

extension MIDICompositionTests {
    func testFlashbackChasesExpressionAndRebasesTimedAndStackedNotes() throws {
        var buffer = MIDIFlashback()
        func send(_ event: MIDITake.Event, _ now: Double) {
            buffer.receive(event, now: now, bpm: 120, tick: nil, cycle: nil)
        }
        send(.control(.bend, -2048), 0)
        send(.control(.modulation, 51), 0.5)
        XCTAssertFalse(buffer.available)
        send(.press(60, 100), 1)
        send(.control(.bend, 128), 1.125)
        send(.control(.bend, 512), 1.125)
        send(.press(64, 72), 1.25)
        send(.control(.modulation, 0), 1.375)
        send(.lift(60), 1.5)
        send(.lift(64), 1.5)
        let timed = buffer.passes(now: 2, tick: nil, playhead: 180, timed: true)
        let controls = buffer.controlPasses(for: timed)
        XCTAssertEqual(controls, [[
            MIDIControlPoint(tick: 180, kind: .bend, value: -2048),
            MIDIControlPoint(tick: 180, kind: .modulation, value: 51),
            MIDIControlPoint(tick: 300, kind: .bend, value: 512),
            MIDIControlPoint(tick: 540, kind: .modulation, value: 0)
        ]])
        let stack = buffer.passes(now: 2, tick: nil, playhead: 720, timed: false)
        XCTAssertEqual(buffer.controlPasses(for: stack), [[
            MIDIControlPoint(tick: 720, kind: .bend, value: -2048),
            MIDIControlPoint(tick: 720, kind: .modulation, value: 51)
        ]])
        var song = MIDIComposition()
        XCTAssertNotNil(song.insertFlashback(timed, controls: controls))
        XCTAssertEqual(song.current.controls.last, MIDIControlPoint(tick: 660, kind: .bend, value: 0))
        XCTAssertEqual(try MIDIComposition.readMIDI(song.midiData()).current.controls, song.current.controls)
        send(.control(.bend, -400), 23)
        send(.press(70, 95), 24)
        let later = buffer.passes(now: 24.5, tick: nil, playhead: 1000, timed: true)
        XCTAssertEqual(later.flatMap { $0 }.map(\.pitch), [70])
        XCTAssertEqual(buffer.controlPasses(for: later), [[MIDIControlPoint(tick: 1000, kind: .bend, value: -400)]])
    }

    func testFlashbackExpressionSkipsEmptyCyclesAndIsolatesAlternateTracks() throws {
        var buffer = MIDIFlashback()
        func send(_ event: MIDITake.Event, _ tick: Int) {
            buffer.receive(event, now: 0, bpm: 120, tick: tick + 480 * 6000, cycle: 480..<960)
        }
        send(.control(.modulation, 50), 499)
        send(.press(65, 96), 520)
        send(.control(.bend, 128), 552)
        send(.lift(65), 600)
        send(.control(.modulation, 75), 1000)
        send(.press(67, 94), 1480)
        send(.control(.bend, 0), 1500)
        send(.lift(67), 1560)
        buffer.finishPlayback(at: 1600 + 480 * 6000)
        let passes = buffer.passes(now: 0, tick: nil, playhead: 0, timed: true)
        let lanes = buffer.controlPasses(for: passes)
        XCTAssertEqual(lanes, [
            [MIDIControlPoint(tick: 520, kind: .modulation, value: 50),
             MIDIControlPoint(tick: 552, kind: .bend, value: 128)],
            [MIDIControlPoint(tick: 520, kind: .bend, value: 128),
             MIDIControlPoint(tick: 520, kind: .modulation, value: 75),
             MIDIControlPoint(tick: 540, kind: .bend, value: 0)]
        ])
        XCTAssertEqual(buffer.controlPasses(for: Array(passes.reversed())), Array(lanes.reversed()))
        var song = MIDIComposition(notes: [MIDINote(pitch: 45, startTick: 0)])
        song.current.sourceChannel = 7
        song.current.controls = [MIDIControlPoint(tick: 100, kind: .bend, value: 777)]
        let source = song.current
        XCTAssertNil(song.insertFlashback(passes, controls: Array(lanes.prefix(1))))
        XCTAssertEqual(song.current, source)
        XCTAssertNotNil(song.insertFlashback(passes, controls: lanes))
        XCTAssertEqual(song.tracks[0], source)
        XCTAssertEqual(song.tracks.count, 3)
        for (index, part) in song.tracks.dropFirst().enumerated() {
            XCTAssertNil(part.sourceChannel)
            XCTAssertEqual(part.controls.filter { $0.tick < 600 }, lanes[index])
            XCTAssertTrue(part.controls.filter { $0.tick == 600 }.allSatisfy { $0.value == 0 })
            XCTAssertEqual(part.muted, index == 0)
        }
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testFlashbackInsertedIntoGapRestoresChannelStateAtEnd() {
        var song = MIDIComposition(notes: [MIDINote(pitch: 48, startTick: 0, durationTicks: 120)])
        song.current.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 120)]
        song.current.controls = [MIDIControlPoint(tick: 60, kind: .modulation, value: 90)]
        let note = MIDINote(pitch: 60, startTick: 300, durationTicks: 120)
        let control = MIDIControlPoint(tick: 300, kind: .bend, value: 8191)
        XCTAssertNotNil(song.insertFlashback([[note]], controls: [[control]]))
        XCTAssertEqual(song.tracks.count, 1)
        XCTAssertEqual(song.current.controls, [
            MIDIControlPoint(tick: 60, kind: .modulation, value: 90), control,
            MIDIControlPoint(tick: 300, kind: .modulation, value: 0),
            MIDIControlPoint(tick: 420, kind: .bend, value: 0),
            MIDIControlPoint(tick: 420, kind: .modulation, value: 90)
        ])
    }
}

extension MIDICompositionTests {
    @MainActor
    func testLayerMuteAndExcerptRespectNoteAndRegionStateWithoutLosingRests() throws {
        let first = MIDINote(pitch: 60, startTick: 0, durationTicks: 120)
        let middle = MIDINote(pitch: 64, startTick: 240, durationTicks: 120)
        let last = MIDINote(pitch: 67, startTick: 480, durationTicks: 120)
        let guitar = MIDINote(pitch: 57, startTick: 0)
        var source = MIDIComposition(notes: [first, middle, last])
        var muted = MIDIRegion(startTick: 480, durationTicks: 120)
        muted.isMuted = true
        source.current.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 360), muted]
        source.tracks.append(MIDITrack(notes: [guitar], program: 24))
        let workspace = MIDIWorkspace(source)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        let targets: Set = [first.id, guitar.id]
        manager.beginUndoGrouping()
        workspace.composition.setNotesMuted(targets, muted: true, across: false)
        XCTAssertTrue(workspace.composition.notes[0].isMuted)
        XCTAssertFalse(workspace.composition.tracks[1].notes[0].isMuted)
        workspace.composition.setNotesMuted(targets, muted: true, across: true)
        manager.endUndoGrouping()
        var song = workspace.composition
        XCTAssertTrue(song.current.isSilenced(last))
        XCTAssertFalse(song.notes[2].isMuted)
        XCTAssertFalse(song.current.isSilenced(middle))
        let ids = Set(song.tracks.flatMap(\.notes).map(\.id))
        let selection = try XCTUnwrap(RollNotes(song, ids: ids))
        XCTAssertEqual(selection.ticks, 0..<600)
        let excerpt = try XCTUnwrap(selection.excerpt(in: song))
        let reloaded = try MIDIComposition.readMIDI(excerpt.midiData(endTick: selection.ticks.count))
        XCTAssertEqual(reloaded.tracks.count, 1)
        XCTAssertEqual(reloaded.notes.map(\.pitch), [64])
        XCTAssertEqual(reloaded.notes.map(\.startTick), [240])
        let quiet = try XCTUnwrap(RollNotes(song, ids: [first.id, guitar.id, last.id]))
        XCTAssertNil(quiet.excerpt(in: song))
        let copies = try XCTUnwrap(selection.paste(into: &song, at: 1920))
        let pasted = song.tracks.flatMap(\.notes).filter { copies.contains($0.id) }
        XCTAssertEqual(pasted.filter(\.isMuted).map(\.pitch), [60, 57])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        manager.undo()
        XCTAssertEqual(workspace.composition, source)
        manager.redo()
        XCTAssertTrue(workspace.composition.tracks[1].notes[0].isMuted)
        var restored = workspace.composition
        restored.setNotesMuted(targets, muted: false, across: true)
        XCTAssertEqual(restored, source)
    }

    func testMutedClipboardPreservesNoteFlagsAcrossLoopAndSplitWithoutGluingAudibleNotes() throws {
        var event = MIDINote(pitch: 60, startTick: 0, durationTicks: 240)
        event.isMuted = true
        var song = MIDIComposition(bars: 4, notes: [event])
        let id = song.current.id
        song.current.setLoop(id, until: 3840, limit: 4)
        let phrase = try XCTUnwrap(MIDIPhrase(song.current, ids: [event.id], time: nil))
        XCTAssertTrue(try XCTUnwrap(phrase.copies(at: 480).first).isMuted)
        let repeatSlice = try XCTUnwrap(MIDIPhrase(song.current, ids: [], time: 1980..<2100))
        XCTAssertEqual(repeatSlice.notes.map(\.durationTicks), [120])
        XCTAssertTrue(try XCTUnwrap(repeatSlice.notes.first).isMuted)
        song.cut(repeatSlice)
        XCTAssertEqual(song.notes.map(\.durationTicks), [240, 60, 60])
        XCTAssertTrue(song.notes.allSatisfy(\.isMuted))
        let pieces = try XCTUnwrap(NoteSplice.divide(every: 120).apply(to: &song, scope: .track, ids: [event.id]))
        XCTAssertEqual(pieces.count, 2)
        XCTAssertTrue(song.notes.allSatisfy(\.isMuted))
        song.setNotesMuted([event.id], muted: false, across: false)
        XCTAssertNil(NoteSplice.join.apply(to: &song, scope: .track, ids: pieces))
        song.setNotesMuted([event.id], muted: true, across: false)
        XCTAssertEqual(NoteSplice.join.apply(to: &song, scope: .track, ids: pieces), [event.id])
        XCTAssertTrue(song.notes.allSatisfy(\.isMuted))
    }

    func testMutedChordAnalysisFollowsLoopWhileNotesRemainEditable() {
        let notes = [60, 64, 67].map { MIDINote(pitch: $0, startTick: 0) }
        var song = MIDIComposition(notes: notes)
        let id = song.current.id
        song.current.setLoop(id, until: 3840, limit: 16)
        XCTAssertEqual(song.current.chord(at: 1950)?.name, "C")
        song.setNotesMuted([notes[1].id], muted: true, across: false)
        XCTAssertNil(song.current.chord(at: 1950))
        XCTAssertEqual(song.current.selectedChords(Set(notes.map(\.id))).first?.name, "C")
        song.setNotesMuted([notes[1].id], muted: false, across: false)
        song.current.regionLayout?[0].isMuted = true
        XCTAssertNil(song.current.chord(at: 30))
        XCTAssertNil(song.current.chord(at: 1950))
        XCTAssertEqual(RollScope.track.layers(in: song).first?.notes, notes)
    }
}

extension MIDICompositionTests {
    func testMuteRangeCountsAttacksInPartialPassesAndDetachesOnlyChangedLoops() throws {
        let left = MIDIRegion(startTick: 120, durationTicks: 480)
        let right = MIDIRegion(startTick: 1440, durationTicks: 240)
        var track = MIDITrack(notes: [
            MIDINote(pitch: 60, startTick: 180, durationTicks: 180),
            MIDINote(pitch: 64, startTick: 540, durationTicks: 60),
            MIDINote(pitch: 67, startTick: 1440, durationTicks: 120)
        ], regionLayout: [left, right])
        track.setLoop(left.id, until: 1210, limit: 2)
        track.setLoop(right.id, until: 1920, limit: 2)
        track.controls = [.init(tick: 180, kind: .bend, value: 4096),
                          .init(tick: 450, kind: .modulation, value: 70),
                          .init(tick: 1500, kind: .bend, value: 0)]
        let original = track
        let expression = track.expandedControls
        XCTAssertEqual(track.muteRangeSummary(120..<1210).count, 5)
        XCTAssertEqual(track.muteRangeSummary(600..<1140).count, 2)
        XCTAssertEqual(track.muteRangeSummary(1140..<1210).count, 1)
        XCTAssertEqual(track.muteRangeSummary(200..<540).count, 0)
        XCTAssertFalse(track.muteRangeSummary(200..<540).allMuted)
        track.setRangeMuted(200..<540, muted: true)
        track.setRangeMuted(600..<1140, muted: false)
        XCTAssertEqual(track, original)
        track.setRangeMuted(600..<1140, muted: true)
        XCTAssertTrue(track.muteRangeSummary(600..<1140).allMuted)
        XCTAssertFalse(track.muteRangeSummary(120..<1210).allMuted)
        XCTAssertEqual(track.loopedRegions.map(\.id), [right.id])
        XCTAssertEqual(track.expandedControls, expression)
        XCTAssertEqual(track.playbackNotes.map(\.startTick), [180, 540, 1140, 1440, 1680])
        var song = MIDIComposition(bars: 2)
        song.current = track
        let loaded = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(loaded.notes.map(\.startTick), track.playbackNotes.map(\.startTick))
        track.setRangeMuted(600..<1140, muted: false)
        XCTAssertEqual(track.playbackNotes.map(\.startTick), original.playbackNotes.map(\.startTick))
    }

    func testMuteRangeRetainsSourceWhenAllOccurrencesAreSelectedAndHonorsRegionMute() {
        var block = MIDIRegion(startTick: 200, durationTicks: 480)
        block.isMuted = true
        let note = MIDINote(pitch: 64, startTick: 260, durationTicks: 140)
        var track = MIDITrack(notes: [note], regionLayout: [block])
        track.setLoop(block.id, until: 1250, limit: 1)
        track.controls = [.init(tick: 360, kind: .modulation, value: 64)]
        let original = track
        let expression = track.expandedControls
        let span = 260..<1221
        XCTAssertEqual(track.muteRangeSummary(span).count, 3)
        XCTAssertFalse(track.muteRangeSummary(span).allMuted)
        track.setRangeMuted(span, muted: true)
        XCTAssertTrue(track.muteRangeSummary(span).allMuted)
        XCTAssertEqual(track.regions, original.regions)
        XCTAssertEqual(track.notes.map(\.id), [note.id])
        track.setRangeMuted(740..<741, muted: true)
        XCTAssertEqual(track.regions, original.regions)
        track.setRangeMuted(740..<741, muted: false)
        XCTAssertTrue(track.loopedRegions.isEmpty)
        XCTAssertEqual(track.notes.map(\.isMuted), [true, false, true])
        XCTAssertEqual(track.regions.first?.isMuted, true)
        XCTAssertTrue(track.playbackNotes.isEmpty)
        XCTAssertTrue(track.playbackControls.isEmpty)
        XCTAssertEqual(track.expandedControls, expression)
    }
}

extension MIDICompositionTests {
    func testTempoCurveRebuildsOnBaseTempoAndExactOpeningChanges() {
        let target = MIDITempoPoint(tick: 960, bpm: 240, curve: MIDITempoCurve(division: 16))
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.tempoEvents = [target]
        let original = song
        XCTAssertEqual(original.tempoMap.microseconds(at: 480), 333_333)
        song.bpm = 60
        XCTAssertEqual(song.tempoMap.microseconds(at: 480), 400_000)
        XCTAssertGreaterThan(song.duration, original.duration)
        XCTAssertEqual(original.tempoMap.microseconds(at: 480), 333_333)

        song.tempoEvents.insert(.init(tick: 0, microseconds: 1_000_123), at: 0)
        let precise = song.tempoMap
        song.bpm = 60
        XCTAssertEqual(song.tempoMap, precise)
        song.bpm = 120
        XCTAssertEqual(song.tempoEvents, [target])
        XCTAssertEqual(song.tempoMap, original.tempoMap)
        song.tempoEvents.removeAll()
        XCTAssertEqual(song.tempoMap.seconds(at: 1920), 2, accuracy: 1e-12)
    }

    @MainActor
    func testCurveOnlyUndoRedoRestoresCompiledTimingAndSerializedAnchors() throws {
        var song = MIDIComposition(bpm: 60, bars: 1)
        song.tempoEvents = [.init(tick: 960, bpm: 240, curve: MIDITempoCurve())]
        let workspace = MIDIWorkspace(song)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        workspace.composition.tempoEvents[0].curve?.bend = -1
        manager.endUndoGrouping()
        let edited = workspace.composition
        // Halfway through this bend the tempo is 60 + (240 - 60) / 4 = 105 BPM.
        XCTAssertEqual(edited.tempoMap.microseconds(at: 480), 571_429)
        XCTAssertNotEqual(edited.tempoMap, song.tempoMap)
        manager.undo()
        XCTAssertEqual(workspace.composition, song)
        XCTAssertEqual(workspace.composition.tempoMap.microseconds(at: 480), 400_000)
        manager.redo()
        XCTAssertEqual(workspace.composition, edited)

        let data = try JSONEncoder().encode(workspace.composition)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(json["tempoMap"])
        XCTAssertNil(json["segments"])
        let anchors = try XCTUnwrap(json["tempoEvents"] as? [[String: Any]])
        XCTAssertEqual(anchors.count, 1)
        XCTAssertNotNil(anchors.first?["curve"])
        // A stale derived value in an external document cannot override the anchors.
        json["tempoMap"] = ["segments": []] as [String: [Int]]
        let reopened = try JSONDecoder().decode(MIDIComposition.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(reopened.tempoMap, edited.tempoMap)
        XCTAssertEqual(reopened.duration, edited.duration, accuracy: 1e-12)
    }

    func testDenseFractionalTempoCurveRoundTripsNegativePrerollAndPartialTail() throws {
        var song = MIDIComposition(bpm: 120, bars: 8, meter: MIDIMeter(7, 8))
        song.tempoEvents = [
            .init(tick: 0, microseconds: 500_123),
            .init(tick: 9607, microseconds: 333_443, curve: MIDITempoCurve(bend: -1, division: 128))
        ]
        let map = song.tempoMap
        XCTAssertEqual(map.seconds(at: -960), -1.000246, accuracy: 1e-12)
        XCTAssertEqual(map.microseconds(at: 9606), map.microseconds(at: 9600))
        XCTAssertEqual(map.microseconds(at: 9607), 333_443)
        let opening = 60_000_000.0 / 500_123
        let closing = 60_000_000.0 / 333_443
        let u = 4800.0 / 9607
        let expected = Int((60_000_000.0 / (opening + (closing - opening) * u * u)).rounded())
        XCTAssertEqual(map.microseconds(at: 4800), expected)
        let samples = map.changes(in: 0..<9608)
        XCTAssertGreaterThan(samples.count, 600)
        XCTAssertEqual(samples.suffix(2).map(\.tick), [9600, 9607])
        let window = PlaybackWindow(end: song.endTick, start: 127, cycle: nil,
                                    leadInBeats: 7, meter: song.meter, song: song)
        XCTAssertEqual(window.padding, 1553)
        XCTAssertEqual(window.beat(at: -1553), 0, accuracy: 1e-12)
        for sample in samples {
            let tick = Double(sample.tick)
            XCTAssertEqual(window.tick(atBeat: window.beat(at: sample.tick)), tick, accuracy: 1e-8)
            for value in [tick - 0.125, tick, tick + 0.125] {
                XCTAssertEqual(map.tick(at: map.seconds(at: value)), value, accuracy: 1e-8)
            }
        }
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition.tempoMap, map)
    }

    func testSubstepAndFlatCurvesKeepAnchorsAndRestartSamplingAtOffGridTick() {
        let curve = MIDITempoCurve(division: 16)
        let map = MIDITempoMap(bpm: 120, events: [
            .init(tick: 7, bpm: 90, curve: curve),
            .init(tick: 251, bpm: 90, curve: curve),
            .init(tick: 491, bpm: 150, curve: curve)
        ])
        XCTAssertEqual(map.microseconds(at: 6), 500_000)
        XCTAssertEqual(map.changes(in: 0..<492).map(\.tick), [7, 251, 371, 491])
        XCTAssertEqual(map.bpm(at: 370), 90)
        XCTAssertEqual(map.bpm(at: 371), 120)
        XCTAssertEqual(map.changes(in: 251..<491), [MIDITempoPoint(tick: 120, bpm: 120)])
        XCTAssertTrue(map.changes(in: 371..<371).isEmpty)
    }
}
