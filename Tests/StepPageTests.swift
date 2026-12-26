import XCTest
@testable import Resona

final class StepPageTests: XCTestCase {
    func testPartialPageAndOffGridEvents() {
        let page = StepPage(tick: 2201, division: 120, endTick: 2201)
        XCTAssertEqual(page.start, 1920)
        XCTAssertEqual(page.count, 3)
        let cells = page.cells([MIDINote(pitch: 60, startTick: 1921),
                                MIDINote(pitch: 60, startTick: 2160, velocity: 55),
                                MIDINote(pitch: 60, startTick: 2160, velocity: 88)])
        XCTAssertEqual(cells[60], [nil, nil, 88])
    }

    func testPageLengthsAlignToProjectAndContainPlayhead() {
        for division in [60, 120, 240] {
            let defaultPage = StepPage(tick: 0, division: division, endTick: 32000)
            XCTAssertEqual(defaultPage.count, 16)
            for length in [16, 32, 64] {
                let size = length * division
                let page = StepPage(tick: size + 1, division: division, endTick: size * 3, length: length)
                XCTAssertEqual(page.start, size)
                XCTAssertEqual(page.end, 2 * size)
                XCTAssertEqual(page.count, length)
                XCTAssertNil(page.column(at: page.start - division))
                XCTAssertEqual(page.column(at: page.start), 0)
                XCTAssertNil(page.column(at: page.start + 1))
                XCTAssertEqual(page.column(at: page.end - division), length - 1)
                XCTAssertNil(page.column(at: page.end))
                let tail = StepPage(tick: size * 2, division: division, endTick: size * 2 + 1, length: length)
                XCTAssertEqual(tail.count, 1)
                XCTAssertEqual(tail.column(at: tail.start), 0)
            }
        }
    }

    func testMuteSummaryUsesExactAttacksAndCountsStackedStepsOnce() throws {
        let page = StepPage(tick: 0, division: 120, endTick: 10000, length: 32)
        var notes = [MIDINote(pitch: 36, startTick: 0, velocity: 72, muted: true),
                     MIDINote(pitch: 36, startTick: 0, velocity: 127, muted: true),
                     MIDINote(pitch: 36, startTick: 1),
                     MIDINote(pitch: 36, startTick: page.end),
                     MIDINote(pitch: 37, startTick: 121)]
        let rows = page.rows(notes)
        let row = try XCTUnwrap(rows[36])
        XCTAssertTrue(row.muted)
        XCTAssertEqual(row.hits, 1)
        XCTAssertEqual(row.velocities[0], 127)
        XCTAssertNil(rows[37])
        notes.append(MIDINote(pitch: 36, startTick: 3720))
        let mixed = try XCTUnwrap(page.rows(notes)[36])
        XCTAssertFalse(mixed.muted)
        XCTAssertEqual(mixed.hits, 2)
    }

    func testLastStepOnLongPageRotatesAndWrapsWithinPage() {
        var song = MIDIComposition(bars: 8, notes: [
            .init(pitch: 36, startTick: 7560), .init(pitch: 36, startTick: 7680)
        ])
        let page = StepPage(tick: 7560, division: 120, endTick: song.endTick, length: 64)
        StepRowEdit.rotateRight.apply(to: &song, page: page, pitch: 36)
        XCTAssertEqual(song.notes.map(\.startTick), [0, 7680])
        StepRowEdit.rotateLeft.apply(to: &song, page: page, pitch: 36)
        XCTAssertEqual(song.notes.map(\.startTick), [7560, 7680])
    }

    func testSnapshotIsReusedUntilGridInputsChange() {
        let cache = StepPageCache()
        var track = MIDITrack(notes: [.init(pitch: 80, startTick: 120, durationTicks: 30)])
        let page = StepPage(tick: 0, division: 120, endTick: 7680)
        let initial = cache.snapshot(page: page, track: track)
        track.volume = 0.6
        let later = StepPage(tick: 1919, division: 120, endTick: 7680)
        XCTAssertTrue(initial === cache.snapshot(page: later, track: track))
        track.notes[0].velocity = 54
        let updated = cache.snapshot(page: page, track: track)
        XCTAssertEqual(updated.rows[80]?.velocities[1], 54)
        XCTAssertFalse(initial === updated)
        track.drums = true
        XCTAssertEqual(cache.snapshot(page: page, track: track).pitches.first, 36)
        let next = StepPage(tick: 1920, division: 120, endTick: 7680)
        XCTAssertTrue(cache.snapshot(page: next, track: track).rows.isEmpty)
        var loop = MIDIRegion(startTick: 0, durationTicks: 7680)
        loop.loopPeriod = 480
        track.regionLayout = [loop]
        let repeated = cache.snapshot(page: next, track: track)
        XCTAssertEqual(repeated.rows[80]?.hits, 4)
        XCTAssertEqual(repeated.rows[80]?.velocities[13], 54)
        track.id = UUID()
        XCTAssertFalse(repeated === cache.snapshot(page: next, track: track))
    }

    func testFollowScrollsOnlyWhenStepLeavesViewport() {
        let page = StepPage(tick: 0, division: 120, endTick: 7680, length: 64)
        func destination(_ index: Int?, width: CGFloat = 384, offset: CGFloat = 0) -> Int? {
            StepFollow(page: page, index: index, width: width).target(offset: offset)
        }
        XCTAssertNil(destination(nil))
        XCTAssertNil(destination(15))
        XCTAssertEqual(destination(16), 16)
        XCTAssertNil(destination(31, offset: 384))
        XCTAssertEqual(destination(0, offset: 384), 0)
        XCTAssertEqual(destination(63, offset: 384), 48)
        XCTAssertNil(destination(63, width: 1536))
        XCTAssertEqual(destination(10, width: 240), 10)
        XCTAssertNil(destination(10, width: 240, offset: 240))
    }
}
