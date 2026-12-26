import AppKit
import XCTest
@testable import Resona

final class StepVoiceTests: XCTestCase {
    func testKitOrderIncludesMutedExtrasOnlyOnTheirAttackPage() {
        let track = MIDITrack(notes: [
            MIDINote(pitch: 81, startTick: 0, durationTicks: 480),
            MIDINote(pitch: 38, startTick: 120),
            MIDINote(pitch: 76, startTick: 240),
            MIDINote(pitch: 76, startTick: 241),
            MIDINote(pitch: 35, startTick: 479, muted: true),
            MIDINote(pitch: 99, startTick: 480)
        ], drums: true)
        let rows = StepVoice.pitches(track: track, range: 120..<480)
        XCTAssertEqual(rows, [36, 38, 37, 39, 42, 46, 44, 41, 45, 48, 49, 51, 35, 76])
    }

    func testRepeatPagesExposeTheSourceVoiceUntilTheLoopEnds() {
        var block = MIDIRegion(startTick: 0, durationTicks: 960)
        block.loopPeriod = 480
        let track = MIDITrack(notes: [MIDINote(pitch: 81, startTick: 60, durationTicks: 60)],
                              regionLayout: [block], drums: true)
        XCTAssertTrue(StepVoice.pitches(track: track, range: 480..<960).contains(81))
        XCTAssertFalse(StepVoice.pitches(track: track, range: 960..<1440).contains(81))
    }

    func testMelodicRowsCenterOnMostUsedOctaveAndRetainOutliers() {
        var track = MIDITrack()
        XCTAssertEqual(StepVoice.pitches(track: track, range: 0..<120), Array((60...71).reversed()))
        track.notes = [20, 20, 20, 20, 49, 54, 127].enumerated().map {
            MIDINote(pitch: $0.element, startTick: $0.offset)
        }
        let rows = StepVoice.pitches(track: track, range: 0..<120)
        XCTAssertEqual(rows, [127] + Array((48...59).reversed()) + [20])
        XCTAssertEqual(StepVoice.pitches(track: track, range: 6..<7), Array((116...127).reversed()))
        XCTAssertEqual(StepVoice.pitches(track: track, range: 0..<1), Array((12...23).reversed()))
    }

    func testKitNamesAndMelodicFallback() {
        XCTAssertEqual(StepVoice.name(pitch: 36, drums: true), "Kick")
        XCTAssertEqual(StepVoice.name(pitch: 38, drums: true), "Snare")
        XCTAssertEqual(StepVoice.name(pitch: 81, drums: true), "Open Triangle")
        XCTAssertEqual(StepVoice.name(pitch: 60, drums: false), "C4")
        XCTAssertEqual(StepVoice.name(pitch: 127, drums: true), "G9")
    }

    @MainActor
    func testAllRowSymbolsAreAvailable() {
        var symbols = Set<String>()
        for drums in [true, false] {
            for pitch in 0...127 {
                symbols.insert(StepVoice.symbol(pitch: pitch, drums: drums))
            }
        }
        for symbol in symbols {
            XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), symbol)
        }
    }

    func testBoundedVisitMatchesExpandedAttacksAcrossPartialRepeats() {
        var a = MIDIRegion(startTick: 10, durationTicks: 987)
        a.loopPeriod = 253
        var b = MIDIRegion(startTick: 1000, durationTicks: 420)
        b.loopPeriod = 200
        let track = MIDITrack(notes: [
            .init(pitch: 80, startTick: 1000, durationTicks: 20),
            .init(pitch: 81, startTick: 252, durationTicks: 10, muted: true),
            .init(pitch: 82, startTick: 10, durationTicks: 10),
            .init(pitch: 83, startTick: 1420, durationTicks: 10)
        ], regionLayout: [a, b], drums: true)
        for range in [0..<1, 10..<253, 253..<600, 600..<1000, 997..<1401, 1401..<1450] {
            var ticks = [Int]()
            let pitches = StepVoice.pitches(track: track, range: range) { _, tick in ticks.append(tick) }
            let expected = track.expandedNotes.filter { range.contains($0.startTick) }
            XCTAssertEqual(ticks.sorted(), expected.map(\.startTick).sorted())
            XCTAssertEqual(Set(pitches.filter { $0 >= 80 }), Set(expected.map(\.pitch)))
        }
    }

    func testLatePageOnlyVisitsLocalAttacksAndKeepsOffGridVoice() {
        var loop = MIDIRegion(startTick: 0, durationTicks: 480000)
        loop.loopPeriod = 240
        let track = MIDITrack(notes: [.init(pitch: 81, startTick: 1, durationTicks: 1)],
                              regionLayout: [loop], drums: true)
        let page = StepPage(tick: 479999, division: 120, endTick: 480000)
        var visits = 0
        _ = StepVoice.pitches(track: track, range: page.start..<page.end) { _, _ in visits += 1 }
        XCTAssertEqual(visits, 8)
        let snapshot = StepPageCache().snapshot(page: page, track: track)
        XCTAssertTrue(snapshot.pitches.contains(81))
        XCTAssertTrue(snapshot.rows.isEmpty)
    }
}
