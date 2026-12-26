import XCTest
@testable import Resona

final class SectionAudioTests: XCTestCase {
    private let bar = MIDIComposition.ticksPerBar

    private func stem(_ regions: [AudioRegion], rate: Double = 48_000) -> AudioStem {
        AudioStem(name: "Guide", bookmark: Data([42]), scoped: true, rate: rate,
                  frames: 300_000, peaks: Data([0, 20, 30]), regions: regions,
                  volume: 0.75, pan: -0.3, equalizer: ChannelEQ(), muted: true, solo: true,
                  trackColor: .orange, trackNotes: "Take 3")
    }

    func testReorderingAcrossTempoChangeRetainsTrimsEnvelopeAndIdentity() throws {
        let envelope = AudioEnvelope(gainDB: -3, fadeIn: 1_000..<90_000, fadeOut: 130_000..<240_000)
        let original = AudioRegion(startTick: 480, firstFrame: 1_000, endFrame: 240_000, envelope: envelope)
        let input = stem([original])
        let old = MIDITempoMap(bpm: 120, events: [.init(tick: bar, bpm: 60)])
        let new = MIDITempoMap(bpm: 60, events: [.init(tick: bar, bpm: 120)])
        let result = try XCTUnwrap(input.arranged([
            SectionSlice(source: bar..<(2 * bar), start: 0),
            SectionSlice(source: 0..<bar, start: bar)
        ], from: old, to: new))
        let head = try XCTUnwrap(result.regions.last)
        let tail = try XCTUnwrap(result.regions.first)
        XCTAssertEqual(result.regions.count, 2)
        XCTAssertEqual(head.id, original.id)
        XCTAssertNotEqual(tail.id, head.id)
        XCTAssertEqual(head.startTick, bar + 480)
        XCTAssertEqual(tail.startTick, 0)
        XCTAssertEqual(head.firstFrame..<head.endFrame, 1_000..<73_000)
        XCTAssertEqual(tail.firstFrame..<tail.endFrame, 73_000..<240_000)
        XCTAssertEqual(tail.envelope, envelope)
        XCTAssertEqual(head.envelope, envelope)
        XCTAssertEqual(tail.envelope?.factor(at: tail.firstFrame), envelope.factor(at: 73_000))
        XCTAssertTrue(result.isValid(tempoMap: new, bars: 2))
        var restored = result
        restored.regions = [original]
        XCTAssertEqual(restored, input)
    }

    func testDeleteSectionCutsOnlyItsFramesAndDropsEmptyTracks() throws {
        let map = MIDITempoMap(bpm: 120, events: [])
        let original = AudioRegion(startTick: 0, firstFrame: 0, endFrame: 288_000)
        let deleted = AudioRegion(startTick: bar, firstFrame: 12_000, endFrame: 108_000)
        let slices = [SectionSlice(source: 0..<bar, start: 0),
                      SectionSlice(source: (2 * bar)..<(3 * bar), start: bar)]
        let result = try XCTUnwrap(stem([original, deleted]).arranged(slices, from: map, to: map))
        XCTAssertEqual(result.regions.map(\.startTick), [0, bar])
        XCTAssertEqual(result.regions.map(\.firstFrame), [0, 192_000])
        XCTAssertEqual(result.regions.map(\.endFrame), [96_000, 288_000])
        XCTAssertEqual(result.playbackRegions(tempoMap: map).count, 2)
        XCTAssertNil(try stem([deleted]).arranged(slices, from: map, to: map))
        XCTAssertNil(try stem([]).arranged(slices, from: map, to: map))
    }

    func testRepeatedSliceGetsUniqueIDAndRespectsOneFrameRoundingAtDestination() throws {
        let map = MIDITempoMap(bpm: 102, events: [])
        let part = AudioRegion(startTick: 0, firstFrame: 200, endFrame: 103_965)
        let input = stem([part], rate: 44_100)
        let result = try XCTUnwrap(input.arranged([
            SectionSlice(source: 0..<bar, start: 0),
            SectionSlice(source: 0..<bar, start: bar)
        ], from: map, to: map))
        XCTAssertEqual(result.regions.first, part)
        XCTAssertEqual(Set(result.regions.map(\.id)).count, 2)
        XCTAssertEqual(result.regions.map(\.visibleFrames), [103_765, 103_764])
        XCTAssertTrue(result.isValid(tempoMap: map, bars: 2))
        var song = MIDIComposition(bpm: 102, bars: 2)
        song.stems = [result]
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testAdjacentCutsRejoinForPlaybackAndIncompatibleTempoFailsInsteadOfTruncating() throws {
        let map = MIDITempoMap(bpm: 120, events: [])
        let part = AudioRegion(startTick: 60, firstFrame: 300, endFrame: 180_000)
        let input = stem([part])
        let slices = [SectionSlice(source: 0..<bar, start: 0),
                      SectionSlice(source: bar..<(2 * bar), start: bar)]
        let result = try XCTUnwrap(input.arranged(slices, from: map, to: map))
        XCTAssertEqual(result.playbackRegions(tempoMap: map), [part])
        XCTAssertThrowsError(try input.arranged(slices, from: map, to: MIDITempoMap(bpm: 144, events: [])))
        XCTAssertEqual(input.regions, [part])
    }

    func testCopyBeforeOriginalRetainsStationaryIdentityAndRejectsOverlappingDestinations() throws {
        let map = MIDITempoMap(bpm: 120, events: [])
        let original = AudioRegion(startTick: bar, firstFrame: 5_000, endFrame: 25_000)
        let source = bar..<(2 * bar)
        let input = stem([original])
        let copy = SectionSlice(source: source, start: 0)
        let result = try XCTUnwrap(input.arranged([copy, SectionSlice(source: source, start: bar)],
                                                  from: map, to: map))
        XCTAssertEqual(result.regions.last, original)
        XCTAssertNotEqual(result.regions.first?.id, original.id)
        XCTAssertThrowsError(try input.arranged([copy, copy], from: map, to: map))
    }
}
