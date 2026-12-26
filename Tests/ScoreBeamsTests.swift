import XCTest
@testable import Resona

final class ScoreBeamsTests: XCTestCase {
    private func layout(_ notes: [MIDINote], meter: MIDIMeter = .common, start: Int = 0) -> ([ScoreGlyph], ScoreBeams) {
        let ticks = start..<(start + meter.at(start).barTicks)
        let measure = ScoreMeasure(notes: notes, ticks: ticks, meter: meter, preferFlats: false)
        let glyphs = ScoreGlyph.arrange(events: measure.events, ticks: ticks, width: 820, flats: false)
        return (glyphs, ScoreBeams(glyphs: glyphs, meter: meter, ticks: ticks))
    }

    private func run(_ length: Int, count: Int, pitch: Int = 60, start: Int = 0) -> [MIDINote] {
        (0..<count).map { MIDINote(pitch: pitch, startTick: start + length * $0, durationTicks: length) }
    }

    func testSimpleBeatsAndStaffsAreIndependent() {
        let (glyphs, beams) = layout(run(240, count: 4) + run(120, count: 4, pitch: 45))
        XCTAssertEqual(beams.groups.map { $0.glyphs.map(\.event.tick) }, [[0, 240], [480, 720], [0, 120, 240, 360]])
        XCTAssertEqual(beams.groups.map(\.levels), [1, 1, 2])
        for glyph in glyphs { XCTAssertEqual(beams.contains(glyph), glyph.event.pitch != nil) }
    }

    func testCompoundBeatsStartAtMeterChange() {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 1099, meter: MIDIMeter(6, 8))])
        let (_, beams) = layout(run(240, count: 6, start: 1099), meter: meter, start: 1099)
        XCTAssertEqual(beams.groups.map { $0.glyphs.map(\.event.tick) }, [[1099, 1339, 1579], [1819, 2059, 2299]])
    }

    func testGapsChordsOverlapsAndUnequalDurationsBreakGroups() {
        let notes = run(120, count: 1) + run(120, count: 2, start: 240)
            + run(120, count: 1, pitch: 64, start: 240)
            + run(240, count: 1, start: 480) + run(120, count: 1, start: 720)
        XCTAssertTrue(layout(notes).1.groups.isEmpty)
        let overlap = run(480, count: 1, pitch: 76) + run(120, count: 3, start: 120)
        XCTAssertTrue(layout(overlap).1.groups.isEmpty)
        XCTAssertTrue(layout(run(120, count: 2, start: 360)).1.groups.isEmpty)
        XCTAssertTrue(layout(run(121, count: 3)).1.groups.isEmpty)
    }

    func testTripletsRequireThreeNotesAndDottedNotesKeepTheirLevel() {
        let (glyphs, beams) = layout(run(160, count: 5))
        XCTAssertEqual(beams.groups.count, 1)
        XCTAssertEqual(beams.groups.first?.triplet, true)
        XCTAssertEqual(glyphs.filter(beams.contains).map(\.event.tick), [0, 160, 320])
        let (_, dotted) = layout(run(180, count: 2))
        XCTAssertEqual(dotted.groups.map(\.levels), [2])
    }

    func testRepeatedSourceIDsOnlySuppressStemsForGroupedAttacks() {
        let first = MIDINote(pitch: 76, startTick: 0, durationTicks: 240)
        var copy = first
        copy.startTick = 480
        let (glyphs, beams) = layout([first, MIDINote(pitch: 74, startTick: 240, durationTicks: 240), copy])
        let attacks = glyphs.filter { $0.event.id == first.id }
        XCTAssertEqual(attacks.map(beams.contains), [true, false])
        XCTAssertEqual(beams.groups.first?.stemUp, false)
    }

    func testSteepMelodyLeavesSpaceForAllBeamLevels() throws {
        for length in [60, 30] {
            var notes = run(length, count: 4)
            notes[1].pitch = 84
            notes[3].pitch = 74
            let group = try XCTUnwrap(layout(notes).1.groups.first)
            XCTAssertEqual(group.levels, length == 60 ? 3 : 4)
            XCTAssertEqual(group.tips.count, 4)
            XCTAssertLessThanOrEqual(abs(group.tips[0].y - group.tips[3].y), 7.01)
            for (tip, glyph) in zip(group.tips, group.glyphs) {
                let length = (glyph.center.y - tip.y) * (group.stemUp ? 1 : -1)
                XCTAssertGreaterThanOrEqual(length, 31.99 + CGFloat(group.levels - 2) * 7)
            }
        }
    }
}
