import XCTest
@testable import Resona

final class ScoreBarTests: XCTestCase {
    func testMarqueeSpansBarsAndSelectsTiedSourceOnce() {
        let held = MIDINote(pitch: 75, startTick: 1440, durationTicks: 960)
        let next = MIDINote(pitch: 70, startTick: 2520)
        let low = MIDINote(pitch: 44, startTick: 2520)
        let index = ScorePageIndex(track: MIDITrack(notes: [held, next, low]), meter: .common, bars: 2)
        func select(_ x: CGFloat, _ width: CGFloat) -> Set<UUID> {
            index.selection(in: CGRect(x: x, y: 160, width: width, height: 90),
                            width: 420, meter: .common, flats: true)
        }
        XCTAssertEqual(select(250, 700), [held.id, next.id])
        XCTAssertEqual(select(420, 100), [held.id])
        XCTAssertTrue(select(-300, 200).isEmpty)
        XCTAssertTrue(select(900, 200).isEmpty)
    }

    func testPageIndexUsesHalfOpenOverlapAcrossShortenedBars() {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 1033, meter: MIDIMeter(3, 8))])
        let held = MIDINote(pitch: 67, startTick: 1000, durationTicks: 800)
        let before = MIDINote(pitch: 50, startTick: 900, durationTicks: 133)
        let after = MIDINote(pitch: 52, startTick: 1033, durationTicks: 720)
        let outside = MIDINote(pitch: 55, startTick: 2473)
        let track = MIDITrack(notes: [outside, after, held, before])
        let index = ScorePageIndex(track: track, meter: meter, bars: 3)
        XCTAssertEqual(index.byBar.map { Set($0.map(\.id)) },
                       [Set([held.id, before.id]), Set([held.id, after.id]), Set([held.id])])

        // Keep the full event in each bucket so the measure can infer both ties.
        let fragments = index.byBar.enumerated().flatMap { bar, notes in
            ScoreMeasure(notes: notes, ticks: meter.range(ofBar: bar), meter: meter, preferFlats: false)
                .events.filter { $0.id == held.id }
        }
        XCTAssertEqual(fragments.map(\.duration), [33, 720, 47])
        XCTAssertEqual(fragments.map(\.tiedFrom), [false, true, true])
        XCTAssertEqual(fragments.map(\.tiedTo), [true, true, false])
    }

    func testMutedLoopKeepsSourceIdentityAndClipsSourceAndPartialRepeat() {
        var loop = MIDIRegion(startTick: 1200, durationTicks: 1140)
        loop.loopPeriod = 480
        loop.isMuted = true
        let source = MIDINote(pitch: 72, startTick: 1320, durationTicks: 500)
        let next = MIDINote(pitch: 76, startTick: loop.endTick, durationTicks: 60)
        let track = MIDITrack(notes: [source, next], regionLayout: [
            loop, MIDIRegion(startTick: loop.endTick, durationTicks: 120)
        ])
        let pages = ScorePageIndex(track: track, meter: .common, bars: 2).byBar
        let repeats = pages.map { $0.filter { $0.id == source.id } }
        XCTAssertEqual(repeats.map { $0.map(\.startTick) }, [[1320, 1800], [1800, 2280]])
        XCTAssertEqual(repeats.map { $0.map(\.durationTicks) }, [[360, 360], [360, 60]])
        XCTAssertTrue(repeats.joined().allSatisfy(\.isMuted))
        XCTAssertEqual(pages.flatMap { $0 }.filter { $0.id != source.id }, [next])
        XCTAssertEqual(track.notes, [source, next])
    }

    func testCacheInvalidatesAfterNoteLoopAndRegionMuteChanges() {
        let cache = ScoreIndexCache()
        var song = MIDIComposition(bars: 2, notes: [.init(pitch: 60, startTick: 0)])
        song.current.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 3840)]
        let initial = cache.index(for: song)
        XCTAssertEqual(cache.index(for: song).byBar, initial.byBar)
        song.current.notes[0].pitch = 47
        XCTAssertEqual(cache.index(for: song).byBar[0].first?.pitch, 47)
        song.current.regionLayout?[0].loopPeriod = 1920
        XCTAssertEqual(cache.index(for: song).byBar[1].first?.startTick, 1920)
        song.current.regionLayout?[0].isMuted = true
        XCTAssertEqual(cache.index(for: song).byBar[1].first?.isMuted, true)
        XCTAssertEqual(initial.byBar[0].first?.pitch, 60)
        XCTAssertTrue(initial.byBar[1].isEmpty)
    }

    func testCacheFollowsActiveTrackBarCountAndMeter() {
        let cache = ScoreIndexCache()
        var song = MIDIComposition(bars: 2)
        song.tracks.append(MIDITrack(notes: [.init(pitch: 64, startTick: 1500, durationTicks: 120)]))
        XCTAssertTrue(cache.index(for: song).byBar.allSatisfy(\.isEmpty))
        song.active = 1
        XCTAssertEqual(cache.index(for: song).byBar.map(\.count), [1, 0])
        song.bars = 3
        XCTAssertEqual(cache.index(for: song).byBar.map(\.count), [1, 0, 0])
        var changed = MIDIComposition(bars: 3, meter: MIDIMeter(3, 4))
        changed.current = song.current
        XCTAssertEqual(cache.index(for: changed).byBar.map(\.count), [0, 1, 0])
    }

    private func chord(_ pitches: [Int], flats: Bool = false) -> [ScoreGlyph] {
        let notes = pitches.map { MIDINote(pitch: $0, startTick: 480) }
        let events = ScoreMeasure(notes: notes, ticks: 0..<1920, meter: .common, preferFlats: flats)
            .events.filter { $0.pitch != nil }
        return ScoreGlyph.arrange(events: events, ticks: 0..<1920, width: 502, flats: flats)
    }

    func testSecondsAlternateNoteheadsAndShareOneStemPerStaff() {
        let glyphs = chord([64, 55, 62, 57, 60])
        let treble = glyphs.filter { !$0.event.bass }
        let bass = glyphs.filter { $0.event.bass }
        XCTAssertEqual(treble.compactMap { $0.event.pitch }, [60, 62, 64])
        XCTAssertEqual(treble.map(\.center.x), [182, 192, 182])
        XCTAssertEqual(treble.map(\.center.y), [250, 245, 240])
        XCTAssertTrue(treble.allSatisfy(\.stemUp))
        XCTAssertEqual(treble.map(\.showStem), [true, false, false])
        XCTAssertEqual(bass.map(\.center.x), [182, 192])
        XCTAssertTrue(bass.allSatisfy { !$0.stemUp })
        XCTAssertEqual(bass.map(\.showStem), [false, true])
    }

    func testMixedLengthsRetainTheirStemsAndTinyGapsDoNotProduceFlags() {
        let notes = [MIDINote(pitch: 60, startTick: 0, durationTicks: 479),
                     MIDINote(pitch: 64, startTick: 0, durationTicks: 240),
                     MIDINote(pitch: 65, startTick: 480)]
        let events = ScoreMeasure(notes: notes, ticks: 0..<1920, meter: .common, preferFlats: false).events
        let glyphs = ScoreGlyph.arrange(events: events, ticks: 0..<1920, width: 502, flats: false)
        let heads = glyphs.filter { $0.event.tick == 0 && !$0.event.bass }
        XCTAssertEqual(heads.filter(\.showStem).count, 2)
        XCTAssertFalse(glyphs.contains { $0.event.pitch == nil && $0.event.duration == 1 })
        XCTAssertEqual(Set(chord([60, 61, 62]).map(\.center.x)).count, 3)
    }

    func testAdjacentAccidentalsOccupyDistinctAbsoluteColumns() {
        for flats in [false, true] {
            let glyphs = chord([61, 63], flats: flats)
            XCTAssertEqual(glyphs.compactMap { $0.event.accidental }, flats ? ["♭", "♭"] : ["♯", "♯"])
            let columns = glyphs.map { $0.center.x - $0.accidentalOffset }
            XCTAssertEqual(Set(columns).count, 2)
        }
    }
}
