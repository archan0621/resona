import XCTest
@testable import Resona

final class SectionControlsTests: XCTestCase {
    func testReorderAndRepeatChaseEveryLaneIncludingDefaults() {
        var track = MIDITrack()
        let kinds = MIDIControlPoint.Kind.allCases
        track.controls = kinds.enumerated().map {
            MIDIControlPoint(tick: 10 + $0.offset, kind: $0.element, value: 9 + $0.offset)
        }
        let slices = [SectionSlice(source: 50..<100, start: 0),
                      SectionSlice(source: 0..<50, start: 50),
                      SectionSlice(source: 0..<50, start: 100)]
        let events = track.arrangedControls(slices)
        XCTAssertEqual(events.count, 5 * kinds.count)
        for (i, kind) in kinds.enumerated() {
            let lane = events.filter { $0.kind == kind }
            XCTAssertEqual(lane.map(\.tick), [0, 50, 60 + i, 100, 110 + i])
            XCTAssertEqual(lane.map(\.value), [9 + i, kind.neutral, 9 + i, kind.neutral, 9 + i])
        }
        XCTAssertEqual(events, MIDIControlPoint.ordered(events))
    }

    func testDeletionChasesSkippedEventsAndBoundaryAttackWinsExactlyOnce() {
        var track = MIDITrack()
        track.controls = [.init(tick: 0, kind: .sustain, value: 127),
                          .init(tick: 480, kind: .sustain, value: 0),
                          .init(tick: 500, kind: .expression, value: 77),
                          .init(tick: 540, kind: .pan, value: 10),
                          .init(tick: 960, kind: .pan, value: 100)]
        let output = track.arrangedControls([.init(source: 0..<480, start: 0),
                                             .init(source: 960..<1440, start: 480)])
        XCTAssertEqual(output, [.init(tick: 0, kind: .sustain, value: 127),
                                .init(tick: 480, kind: .pan, value: 100),
                                .init(tick: 480, kind: .expression, value: 77),
                                .init(tick: 480, kind: .sustain, value: 0)])
    }

    func testLinkedPrefixStaysEditableAndOffsetCutsIncludeEachLoopPass() throws {
        var track = MIDITrack()
        var loop = MIDIRegion(startTick: 0, durationTicks: 1920)
        loop.loopPeriod = 480
        track.regionLayout = [loop]
        track.controls = [.init(tick: 120, kind: .modulation, value: 80)]
        let slices = [SectionSlice(source: 0..<960, start: 0),
                      SectionSlice(source: 700..<1560, start: 960)]
        let edited = try XCTUnwrap(track.arranged(slices, meter: .common))
        XCTAssertEqual(edited.loopedRegions.count, 1)
        XCTAssertEqual(edited.controls.map(\.tick), [120, 1220, 1340, 1700])
        XCTAssertEqual(edited.controls.map(\.value), [80, 0, 80, 0])
        XCTAssertEqual(edited.expandedControls.map(\.tick), [120, 480, 600, 1220, 1340, 1700])
        let standalone = track.arrangedControls([.init(source: 700..<1560, start: 0)])
        XCTAssertEqual(standalone.map(\.tick), [0, 260, 380, 740])
        XCTAssertEqual(standalone.map(\.value), [80, 0, 80, 0])
    }

    func testMutedMaterialStaysEditableButDoesNotLeakAndReleaseAtProjectEndSurvives() {
        var track = MIDITrack()
        var mute = MIDIRegion(startTick: 120, durationTicks: 120)
        mute.isMuted = true
        track.regionLayout = [mute]
        track.controls = [.init(tick: 90, kind: .volume, value: 100),
                          .init(tick: 130, kind: .sustain, value: 127),
                          .init(tick: 240, kind: .pan, value: 32),
                          .init(tick: 300, kind: .sustain, value: 127),
                          .init(tick: 480, kind: .sustain, value: 0)]
        let whole = SectionSlice(source: 0..<480, start: 0, projectEnd: 480)
        XCTAssertEqual(track.arrangedControls([whole]), track.controls)
        let end = SectionSlice(source: 240..<480, start: 0, projectEnd: 480)
        XCTAssertEqual(track.arrangedControls([end]), [
            .init(tick: 0, kind: .volume, value: 100), .init(tick: 0, kind: .pan, value: 32),
            .init(tick: 60, kind: .sustain, value: 127), .init(tick: 240, kind: .sustain, value: 0)
        ])
        let cut = SectionSlice(source: 0..<240, start: 0, projectEnd: 480)
        XCTAssertEqual(track.arrangedControls([cut]), Array(track.controls.prefix(2)))
        XCTAssertTrue(track.arrangedControls([]).isEmpty)
    }
}
