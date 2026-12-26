import XCTest
@testable import Resona

final class SectionTempoTests: XCTestCase {
    private func verifyClock(_ song: MIDIComposition, _ slices: [SectionSlice]) throws -> [MIDITempoPoint] {
        let tempo = try XCTUnwrap(song.arrangedTempo(slices))
        let clock = MIDITempoMap(bpm: tempo.bpm, events: tempo.events)
        var seconds = 0.0
        for slice in slices {
            let range = slice.source
            for tick in range {
                XCTAssertEqual(clock.microseconds(at: tick + slice.delta), song.tempoMap.microseconds(at: tick))
            }
            seconds += song.tempoMap.seconds(at: Double(range.upperBound))
                - song.tempoMap.seconds(at: Double(range.lowerBound))
            XCTAssertEqual(clock.seconds(at: Double(slice.start + range.count)), seconds, accuracy: 1e-9)
        }
        return tempo.events
    }

    func testContiguousSectionsRetainAuthoredRampAndExactOpening() throws {
        var song = MIDIComposition(bars: 2)
        song.tempoEvents = [.init(tick: 0, microseconds: 500123),
                            .init(tick: 3011, bpm: 185, curve: .init(bend: -0.6, division: 32))]
        let events = try verifyClock(song, [.init(source: 0..<1920, start: 0),
                                            .init(source: 1920..<3840, start: 1920)])
        XCTAssertEqual(events, song.tempoEvents)
    }

    func testReorderedAndCopiedRampFragmentsMatchEveryPlaybackTick() throws {
        var song = MIDIComposition(bars: 3)
        let curve = MIDITempoCurve(bend: 0.8, division: 128)
        song.tempoEvents = [.init(tick: 3200, bpm: 244, curve: curve),
                            .init(tick: 3800, bpm: 95),
                            .init(tick: 4700, bpm: 130, curve: curve)]
        let events = try verifyClock(song, [.init(source: 1111..<2502, start: 0),
                                            .init(source: 0..<1111, start: 1391),
                                            .init(source: 1111..<2502, start: 2502),
                                            .init(source: 2899..<5000, start: 3893)])
        XCTAssertEqual(events.filter { $0.curve != nil }, [.init(tick: 5694, bpm: 130, curve: curve)])
    }

    func testRemovingOpeningSectionPromotesExactTempoAndPreservesSubsequentRamp() throws {
        var song = MIDIComposition(bars: 2)
        let curve = MIDITempoCurve(bend: 1)
        song.tempoEvents = [.init(tick: 1920, microseconds: 610123, curve: .init()),
                            .init(tick: 3600, bpm: 147, curve: curve)]
        let events = try verifyClock(song, [.init(source: 1920..<3840, start: 0)])
        XCTAssertEqual(events, [.init(tick: 0, microseconds: 610123), .init(tick: 1680, bpm: 147, curve: curve)])
    }

    func testSameTempoAtJoinStillAnchorsFollowingRamp() throws {
        var song = MIDIComposition(bars: 2)
        let curve = MIDITempoCurve(bend: -1)
        song.tempoEvents = [.init(tick: 960, bpm: 200, curve: curve), .init(tick: 1920, bpm: 120)]
        let order = [SectionSlice(source: 1920..<3840, start: 0), SectionSlice(source: 0..<1920, start: 1920)]
        let events = try verifyClock(song, order)
        XCTAssertEqual(events, [.init(tick: 1920, bpm: 120), .init(tick: 2880, bpm: 200, curve: curve)])
        XCTAssertTrue(try verifyClock(MIDIComposition(bars: 2), order).isEmpty)
    }

    func testInvalidSlicesDoNotProducePartialMaps() {
        let song = MIDIComposition(bars: 1)
        XCTAssertNil(song.arrangedTempo([]))
        for source in [-1..<1, 0..<0, 0..<Int.max] {
            XCTAssertNil(song.arrangedTempo([.init(source: source, start: 0)]))
        }
        for start in [9, 11] {
            XCTAssertNil(song.arrangedTempo([.init(source: 0..<10, start: 0), .init(source: 100..<200, start: start)]))
        }
    }
}
