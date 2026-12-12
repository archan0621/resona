import XCTest
@testable import Resona

final class MIDITransformTests: XCTestCase {
    func testReplacementEventsAndContextUseOneAuditionRange() throws {
        let source = MIDINote(pitch: 60, startTick: 480, durationTicks: 480)
        let hidden = MIDINote(pitch: 44, startTick: 720)
        var original = MIDIComposition(notes: [source, hidden])
        original.tracks.append(MIDITrack(notes: [MIDINote(pitch: 55, startTick: 480)], program: 24))
        var preview = original
        let replacements = [480, 720, 960].map { MIDINote(pitch: 72, startTick: $0, durationTicks: 120) }
        preview.notes = replacements + [hidden]
        let ids = Set(replacements.map(\.id))
        let isolated = try XCTUnwrap(MIDITransformLoop(original: original, preview: preview, ids: [source.id], previewIDs: ids))
        XCTAssertEqual(isolated.cycle, 480..<1440)
        XCTAssertEqual(isolated.original.notes, [source])
        XCTAssertEqual(isolated.preview.notes, replacements)
        let mix = try XCTUnwrap(MIDITransformLoop(original: original, preview: preview, ids: [source.id], previewIDs: ids, inMix: true))
        XCTAssertEqual(mix.cycle, isolated.cycle)
        XCTAssertEqual(mix.preview, preview)
        XCTAssertEqual(mix.original, original)
    }

    func testRegionGroupAndPartialLoopTransformTargets() throws {
        let a = MIDINote(pitch: 60, startTick: 120)
        let b = MIDINote(pitch: 67, startTick: 0)
        var song = MIDIComposition(bars: 4, notes: [a])
        song.current.setLoop(song.current.id, until: 5760, limit: 4)
        song.tracks.append(MIDITrack(notes: [b, MIDINote(pitch: 48, startTick: 2400)],
                                      regionLayout: [MIDIRegion(start: 0, bars: 1), MIDIRegion(start: 1, bars: 1)]))
        let keys = Set(song.tracks.map { RegionKey(track: $0.id, region: $0.regions[0].id) })
        let group = try XCTUnwrap(MIDITransformSelection(song, selection: .init(regions: keys)))
        XCTAssertEqual(group.ids, [a.id, b.id])
        XCTAssertEqual(group.song, song)
        let pass = try XCTUnwrap(MIDITransformSelection(song, selection: .init(time: 1920..<2400)))
        XCTAssertEqual(pass.ids.count, 1)
        XCTAssertEqual(pass.song.notes.filter { pass.ids.contains($0.id) }.map(\.startTick), [2040])
        XCTAssertEqual(pass.song.tracks[1], song.tracks[1])
        XCTAssertEqual(song.current.loopedRegions.count, 1)
        XCTAssertNil(MIDITransformSelection(song, selection: .init(time: 600..<1800)))
        XCTAssertNil(MIDITransformSelection(song, selection: .init()))
    }

    @MainActor
    func testAuditionActuallyOutputsAudioAcrossReplacementAndSwitchBack() async throws {
        let source = MIDINote(pitch: 60, startTick: 480, durationTicks: 360)
        let original = MIDIComposition(bpm: 150, notes: [source])
        var preview = original
        preview.notes = [480, 600, 720, 840].map { MIDINote(pitch: 76, startTick: $0, durationTicks: 90) }
        let loop = try XCTUnwrap(MIDITransformLoop(original: original, preview: preview, ids: [source.id],
                                                    previewIDs: Set(preview.notes.map(\.id))))
        let player = MIDITransport()
        try player.play(loop.original, cycle: loop.cycle)
        defer { player.stop() }
        let meters = player.levels
        var active = loop.original
        for version in [loop.original, loop.preview, loop.original] {
            try player.synchronize(from: active, to: version)
            active = version
            var peak: Float = 0
            for _ in 0..<16 {
                try await Task.sleep(for: .milliseconds(50))
                player.update()
                peak = max(peak, meters.tracks[original.current.id]?.left ?? 0)
            }
            XCTAssertGreaterThan(peak, 0.001)
            XCTAssertTrue(player.levels === meters)
            XCTAssertTrue(player.isPlaying)
        }
    }
}
