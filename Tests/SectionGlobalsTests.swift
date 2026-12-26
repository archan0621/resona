import XCTest
@testable import Resona

final class SectionGlobalsTests: XCTestCase {
    private func slices(_ bars: [Int], _ meter: MIDIMeter = .common) -> [SectionSlice] {
        var start = 0
        return bars.map { bar in
            let range = meter.range(ofBar: bar)
            defer { start += range.count }
            return SectionSlice(source: range, start: start)
        }
    }

    func testPartialBarRequiresAResetEvenWithMatchingSignatures() throws {
        let original = MIDIMeter(4, 4, changes: [.init(tick: 1033, meter: MIDIMeter(3, 4))])
        let song = MIDIComposition(bars: 3, meter: original)
        let moved = try XCTUnwrap(song.arrangedMeter(slices([0, 0, 1, 2], original)))
        XCTAssertEqual(moved.changes, [.init(tick: 1033, meter: .common),
                                       .init(tick: 2066, meter: MIDIMeter(3, 4))])
        XCTAssertEqual(moved.range(ofBar: 3), 3506..<4946)
        XCTAssertNil(song.arrangedMeter(slices([1, 2, 0], original)))
        XCTAssertEqual(song.arrangedMeter(slices([1, 2], original)), MIDIMeter(3, 4))
    }

    func testInternalMeterEventsTravelTogetherAndSurviveRoundTrip() throws {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 1920, meter: MIDIMeter(7, 8)),
                                             .init(tick: 3600, meter: MIDIMeter(3, 4))])
        let song = MIDIComposition(bars: 4, meter: meter)
        let order = [SectionSlice(source: 1920..<5040, start: 0),
                     SectionSlice(source: 0..<1920, start: 3120)]
        let moved = try XCTUnwrap(song.arrangedMeter(order))
        XCTAssertEqual(moved.at(0), MIDIMeter(7, 8))
        XCTAssertEqual(moved.at(1680), MIDIMeter(3, 4))
        XCTAssertEqual(moved.at(3120), .common)
        XCTAssertEqual(moved.tick(atBar: 3), 5040)
        let bytes = try JSONEncoder().encode(MIDIComposition(bars: 3, meter: moved))
        XCTAssertEqual(try JSONDecoder().decode(MIDIComposition.self, from: bytes).meter, moved)
    }

    func testRejectsUnalignedSourcesGapsAndOversizedArrangements() {
        let song = MIDIComposition(bars: 1)
        XCTAssertNil(song.arrangedMeter([]))
        XCTAssertNil(song.arrangedMeter([SectionSlice(source: 0..<1919, start: 0)]))
        XCTAssertNil(song.arrangedMeter([SectionSlice(source: 1..<1920, start: 0)]))
        XCTAssertNil(song.arrangedMeter([SectionSlice(source: 0..<1920, start: 1)]))
        XCTAssertNil(song.arrangedMeter(slices([1])))
        XCTAssertEqual(song.arrangedMeter(slices(Array(repeating: 0, count: 1024))), .common)
        XCTAssertNil(song.arrangedMeter(slices(Array(repeating: 0, count: 1025))))
    }

    func testKeysRestoreInheritedValuesAndKeepExplicitChanges() {
        var song = MIDIComposition(bars: 4)
        let a = MIDIKeySignature(fifths: 1, minor: false)
        let b = MIDIKeySignature(fifths: -2, minor: true)
        let c = MIDIKeySignature(fifths: 3, minor: true)
        song.keyChanges = [.init(tick: 0, key: a), .init(tick: 2040, key: b), .init(tick: 3840, key: c)]
        let changes = song.arrangedKeys(slices([3, 1, 0, 2, 3]))
        XCTAssertEqual(changes, [.init(tick: 0, key: c), .init(tick: 1920, key: a),
                                 .init(tick: 2040, key: b), .init(tick: 3840, key: a),
                                 .init(tick: 5760, key: c)])
        XCTAssertTrue(KeyChange.valid(changes, limit: 9600))
        song.keyChanges.removeFirst()
        XCTAssertEqual(song.arrangedKeys(slices([0, 1])), [.init(tick: 2040, key: b)])
    }

    func testChordFragmentsRetainOriginalIdentityOnEarliestSourceAndCopiesGetNewIDs() throws {
        var song = MIDIComposition(bars: 3)
        let block = ChordBlock(chord: try XCTUnwrap(MIDIChord(symbol: "Dm/F")), startTick: 1680, durationTicks: 2400)
        song.chords = [block]
        XCTAssertEqual(song.arrangedChords(slices([0, 1, 2])), [block])
        let moved = song.arrangedChords(slices([1, 2, 0, 1]))
        XCTAssertEqual(moved.map(\.ticks), [0..<2160, 5520..<7680])
        XCTAssertEqual(moved.map(\.chord), [block.chord, block.chord])
        XCTAssertEqual(moved.last?.id, block.id)
        XCTAssertTrue(ChordBlock.valid(moved, limit: 7680))
        let copies = song.arrangedChords(slices([1, 1]))
        XCTAssertEqual(copies.map(\.ticks), [0..<1920, 1920..<3840])
        XCTAssertTrue(ChordBlock.valid(copies, limit: 3840))
        XCTAssertEqual(song.arrangedChords(slices([0, 2])).map(\.ticks), [1680..<1920, 1920..<2160])
    }

    func testMarkerBoundaryBelongsToFollowingSliceOnly() {
        var song = MIDIComposition(bars: 3)
        song.markers = [.init(tick: 1919, name: "End"), .init(tick: 1920, name: "후렴"),
                        .init(tick: 3840, name: "Outro")]
        let moved = song.arrangedMarkers(slices([1, 0, 1]))
        XCTAssertEqual(moved, [.init(tick: 0, name: "후렴"), .init(tick: 3839, name: "End"),
                               .init(tick: 3840, name: "후렴")])
        XCTAssertTrue(MIDIMarker.valid(moved, limit: 5760))
    }
}
