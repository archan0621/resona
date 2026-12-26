import XCTest
@testable import Resona

final class SectionTrackTests: XCTestCase {
    private func slice(_ source: Range<Int>, _ start: Int) -> SectionSlice {
        SectionSlice(source: source, start: start)
    }

    func testReorderingSplitsHeldNotesAndKeepsIdentityOnOriginalAttack() throws {
        let note = MIDINote(pitch: 48, startTick: 1800, durationTicks: 360, velocity: 81, muted: true)
        let region = MIDIRegion(startTick: 0, durationTicks: 3840)
        var track = MIDITrack(notes: [note], regionLayout: [region])
        track.name = "Part"
        track.volume = 0.75
        track.pan = -0.25
        track.solo = true
        track.equalizer = ChannelEQ()
        let output = try XCTUnwrap(track.arranged([slice(1920..<3840, 0), slice(0..<1920, 1920)], meter: .common))
        XCTAssertEqual(output.id, track.id)
        XCTAssertEqual(output.name, track.name)
        XCTAssertEqual(output.volume, track.volume)
        XCTAssertEqual(output.pan, track.pan)
        XCTAssertEqual(output.solo, track.solo)
        XCTAssertEqual(output.equalizer, track.equalizer)
        XCTAssertEqual(output.regions.map(\.ticks), [0..<1920, 1920..<3840])
        XCTAssertEqual(output.regions.last?.id, region.id)
        XCTAssertEqual(Set(output.regions.map(\.id)).count, 2)
        XCTAssertEqual(output.notes.map(\.startTick), [0, 3720])
        XCTAssertEqual(output.notes.map(\.durationTicks), [240, 120])
        XCTAssertEqual(output.notes.last?.id, note.id)
        XCTAssertEqual(Set(output.notes.map(\.id)).count, 2)
        XCTAssertTrue(output.notes.allSatisfy { $0.velocity == 81 && $0.isMuted })
    }

    func testDuplicateMutedLoopKeepsSourcesAndIndependentCopies() throws {
        var loop = MIDIRegion(startTick: 0, durationTicks: 1920)
        loop.loopPeriod = 480
        loop.isMuted = true
        let note = MIDINote(pitch: 62, startTick: 60, durationTicks: 240, originalTick: 45)
        let track = MIDITrack(notes: [note], regionLayout: [loop])
        let output = try XCTUnwrap(track.arranged([slice(0..<1920, 0), slice(0..<1920, 1920)], meter: .common))
        XCTAssertEqual(output.regions.first, loop)
        XCTAssertEqual(output.loopedRegions.count, 2)
        XCTAssertTrue(output.regions.allSatisfy { $0.loopPeriod == 480 && $0.isMuted })
        XCTAssertEqual(Set(output.regions.map(\.id)).count, 2)
        XCTAssertEqual(output.notes.first, note)
        XCTAssertEqual(output.notes.map(\.originalTick), [45, 1965])
        XCTAssertEqual(Set(output.notes.map(\.id)).count, 2)
        XCTAssertEqual(output.expandedNotes.map(\.startTick), [60, 540, 1020, 1500, 1980, 2460, 2940, 3420])
        XCTAssertTrue(output.playbackNotes.isEmpty)
        var project = MIDIComposition(bars: 2)
        project.current = output
        XCTAssertEqual(try MIDIProject.read(MIDIProject(project).data()).composition, project)
    }

    func testCutIntoLoopMaterializesOnlyIntersectingPasses() throws {
        var loop = MIDIRegion(startTick: 0, durationTicks: 1920)
        loop.loopPeriod = 480
        let track = MIDITrack(notes: [.init(pitch: 53, startTick: 120, durationTicks: 300)], regionLayout: [loop])
        let cut = try XCTUnwrap(track.arranged([slice(240..<1060, 0)], meter: .common))
        XCTAssertTrue(cut.loopedRegions.isEmpty)
        XCTAssertEqual(cut.regions.map(\.ticks), [0..<820])
        XCTAssertEqual(cut.notes.map(\.startTick), [0, 360])
        XCTAssertEqual(cut.notes.map(\.durationTicks), [180, 300])
        let tail = try XCTUnwrap(track.arranged([slice(960..<1280, 0)], meter: .common))
        XCTAssertEqual(tail.notes.map(\.startTick), [120])
        XCTAssertEqual(tail.notes.map(\.durationTicks), [200])
        let prefix = try XCTUnwrap(track.arranged([slice(0..<1060, 0)], meter: .common))
        XCTAssertEqual(prefix.loopedRegions.first?.loopPeriod, 480)
        XCTAssertEqual(prefix.notes.count, 1)
        XCTAssertEqual(prefix.playbackNotes.map(\.startTick), [120, 600])
    }

    func testDeleteUsesNewGridPreservesAutomationAndDetachesGeneratedParts() throws {
        let note = MIDINote(pitch: 44, startTick: 2000, durationTicks: 375, originalPitch: 45, originalTick: 1980)
        var track = MIDITrack(notes: [note])
        track.controls = [.init(tick: 2200, kind: .pan, value: 77)]
        track.accompaniment = .bass
        track.performance = PerformanceMap(base: PlayingStyle(pattern: .bass))
        let slices = [slice(1920..<3360, 0)]
        let meter = MIDIMeter(3, 4)
        let output = try XCTUnwrap(track.arranged(slices, meter: meter))
        XCTAssertEqual(output.meter, meter)
        XCTAssertEqual(output.notes.first?.originalPitch, 45)
        XCTAssertEqual(output.notes.first?.originalTick, 60)
        XCTAssertEqual(output.notes.first?.startTick, 80)
        XCTAssertEqual(output.notes.first?.durationTicks, 375)
        XCTAssertTrue(output.controls.contains(.init(tick: 280, kind: .pan, value: 77)))
        XCTAssertNil(output.accompaniment)
        XCTAssertNil(output.performance)
        track.accompaniment = nil
        track.session = SessionSettings(role: .bass)
        XCTAssertNil(try XCTUnwrap(track.arranged(slices, meter: meter)).session)
    }

    func testEmptyTrackAndInvalidSlices() throws {
        let track = MIDITrack()
        let moved = try XCTUnwrap(track.arranged([slice(1920..<3840, 0)], meter: .common))
        XCTAssertTrue(moved.isPlaceholder)
        XCTAssertNil(track.arranged([], meter: .common))
        XCTAssertNil(track.arranged([slice(0..<0, 0)], meter: .common))
        XCTAssertNil(track.arranged([slice(-1..<1, 0)], meter: .common))
        XCTAssertNil(track.arranged([slice(0..<480, 0), slice(480..<960, 481)], meter: .common))
        XCTAssertNil(track.arranged([slice(0..<480, Int.max)], meter: .common))
    }
}
