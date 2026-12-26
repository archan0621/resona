import XCTest
@testable import Resona

final class StepGridTests: XCTestCase {
    func testVelocityAndEraseOnlyAffectMatchingAttacksOnActiveTrack() {
        let events = [
            MIDINote(pitch: 36, startTick: 0, durationTicks: 240),
            MIDINote(pitch: 36, startTick: 120, durationTicks: 31, velocity: 60, originalTick: 127),
            MIDINote(pitch: 36, startTick: 120, durationTicks: 82, velocity: 90, muted: true),
            MIDINote(pitch: 38, startTick: 120, durationTicks: 80),
            MIDINote(pitch: 36, startTick: 121, durationTicks: 32)
        ]
        var song = MIDIComposition(bars: 1, notes: events)
        song.duplicateTrack(0)
        let before = song
        StepGrid.apply(to: &song, pitch: 36, tick: 120, length: 120, velocity: 127)
        var expected = before.notes
        expected[1].velocity = 127
        expected[2].velocity = 127
        XCTAssertEqual(song.notes, expected)
        StepGrid.apply(to: &song, pitch: 36, tick: 120, length: 120, velocity: nil)
        XCTAssertEqual(song.notes, [expected[0], expected[3], expected[4]])
        XCTAssertEqual(song.tracks[0], before.tracks[0])
    }

    func testNewGateGrowsRegionFillsGapAndRespectsFollowingRegion() throws {
        var song = MIDIComposition(bars: 2, meter: MIDIMeter(3, 8))
        let first = MIDIRegion(startTick: 0, durationTicks: 120)
        let second = MIDIRegion(startTick: 960, durationTicks: 240)
        song.current.regionLayout = [first, second]
        StepGrid.apply(to: &song, pitch: 40, tick: 100, length: 80, velocity: 1)
        XCTAssertEqual(song.current.regions.first?.ticks, 0..<180)
        StepGrid.apply(to: &song, pitch: 41, tick: 800, length: 300, velocity: 75)
        XCTAssertEqual(song.current.regions.map(\.ticks), [0..<180, 720..<960, 960..<1200])
        XCTAssertEqual(song.notes.last?.durationTicks, 160)
        StepGrid.apply(to: &song, pitch: 41, tick: 740, length: 200, velocity: 70)
        XCTAssertEqual(song.notes.first { $0.startTick == 740 }?.durationTicks, 60)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testSourceGateAndRepeatEditsProtectOtherPassesAndControllers() throws {
        var song = MIDIComposition(bars: 1)
        var first = MIDIRegion(startTick: 0, durationTicks: 1080)
        first.loopPeriod = 480
        var second = MIDIRegion(startTick: 1200, durationTicks: 720)
        second.loopPeriod = 240
        song.current.regionLayout = [first, second]
        song.current.controls = [.init(tick: 60, kind: .modulation, value: 33)]
        StepGrid.apply(to: &song, pitch: 45, tick: 60, length: 900, velocity: 68)
        XCTAssertEqual(song.current.expandedNotes.map(\.durationTicks), [420, 420, 60])
        let linked = song
        StepGrid.apply(to: &song, pitch: 45, tick: 540, length: 100, velocity: 68)
        StepGrid.apply(to: &song, pitch: 45, tick: 541, length: 100, velocity: nil)
        XCTAssertEqual(song, linked)
        StepGrid.apply(to: &song, pitch: 45, tick: 540, length: 100, velocity: 92)
        XCTAssertEqual(song.notes.map(\.velocity), [68, 92, 68])
        XCTAssertEqual(song.notes.map(\.durationTicks), [420, 420, 60])
        XCTAssertEqual(song.current.loopedRegions, [second])
        XCTAssertEqual(song.current.expandedControls, linked.current.expandedControls)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)

        song = linked
        StepGrid.apply(to: &song, pitch: 45, tick: 1020, length: 120, velocity: nil)
        XCTAssertEqual(song.notes.map(\.startTick), [60, 540])
        XCTAssertEqual(song.current.loopedRegions, [second])
    }

    func testInvalidCellsAndOversizedGatesCannotGrowTheProject() {
        var song = MIDIComposition(bars: 1)
        let before = song
        for tick in [Int.min, -1, song.endTick, Int.max] {
            StepGrid.apply(to: &song, pitch: 36, tick: tick, length: 120, velocity: 100)
        }
        for pitch in [-1, 128] {
            StepGrid.apply(to: &song, pitch: pitch, tick: 0, length: 120, velocity: 100)
        }
        for velocity in [0, 128] {
            StepGrid.apply(to: &song, pitch: 36, tick: 0, length: 120, velocity: velocity)
        }
        StepGrid.apply(to: &song, pitch: 36, tick: 0, length: 0, velocity: 100)
        XCTAssertEqual(song, before)
        StepGrid.apply(to: &song, pitch: 127, tick: 1919, length: .max, velocity: 127)
        XCTAssertEqual(song.notes.first?.durationTicks, 1)
        XCTAssertEqual(song.bars, 1)
    }

    func testInsertionThatWouldExceedLoopBudgetIsRejectedAtomically() {
        var song = MIDIComposition(bars: 1024)
        var block = MIDIRegion(startTick: 0, durationTicks: song.endTick)
        block.loopPeriod = 1
        song.current.regionLayout = [block]
        let original = song
        StepGrid.apply(to: &song, pitch: 36, tick: 0, length: 1, velocity: 100)
        XCTAssertEqual(song, original)
    }
}
