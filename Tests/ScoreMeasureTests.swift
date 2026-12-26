import XCTest
@testable import Resona

final class ScoreMeasureTests: XCTestCase {
    func testSharedCoverageForPolyphonyAndIndependentStaffRests() {
        let notes = [
            MIDINote(pitch: 67, startTick: 0, durationTicks: 240),
            MIDINote(pitch: 60, startTick: 0, durationTicks: 960),
            MIDINote(pitch: 64, startTick: 480, durationTicks: 720),
            MIDINote(pitch: 59, startTick: 720, durationTicks: 240, muted: true)
        ]
        let bar = ScoreMeasure(notes: notes, ticks: 0..<1920, meter: .common, preferFlats: false)
        let treble = bar.events.filter { !$0.bass }
        let bass = bar.events.filter(\.bass)
        XCTAssertEqual(treble.compactMap(\.pitch), [60, 67, 64])
        XCTAssertEqual(treble.filter { $0.id == nil }.map(\.tick), [1200, 1440])
        XCTAssertEqual(treble.filter { $0.id == nil }.map(\.duration), [240, 480])
        XCTAssertEqual(bass.map(\.duration), [720, 240, 960])
        XCTAssertEqual(bass.first?.baseDuration, 480)
        XCTAssertEqual(bass.first?.dotted, true)
        XCTAssertEqual(bass.first { $0.pitch == 59 }?.muted, true)
        XCTAssertTrue(bar.events.filter { $0.pitch == nil }.allSatisfy {
            $0.id == nil && !$0.tiedFrom && !$0.tiedTo && $0.accidental == nil && !$0.muted
        })
    }

    func testTiesKeepSourceIdentityAndDoNotCarryAccidentalsIntoNewBar() {
        let hold = MIDINote(pitch: 61, startTick: 720, durationTicks: 1680)
        let next = MIDINote(pitch: 61, startTick: 2400)
        let original = [next, hold]
        let a = ScoreMeasure(notes: original, ticks: 0..<1920, meter: .common, preferFlats: false)
        let b = ScoreMeasure(notes: original, ticks: 1920..<3840, meter: .common, preferFlats: false)
        let parts = (a.events + b.events).filter { $0.id == hold.id }
        XCTAssertEqual(parts.map(\.tick), [720, 1680, 1920])
        XCTAssertEqual(parts.map(\.duration), [960, 240, 480])
        XCTAssertEqual(parts.map(\.accidental), ["♯", nil, nil])
        XCTAssertEqual(parts.map(\.tiedFrom), [false, true, true])
        XCTAssertEqual(parts.map(\.tiedTo), [true, true, false])
        XCTAssertEqual(b.events.first { $0.id == next.id }?.accidental, "♯")
        XCTAssertEqual(parts.reduce(0) { $0 + $1.duration }, hold.durationTicks)
    }

    func testAccidentalsRespectOctavesCancellationsAndConflictingChordSpellings() {
        let notes = [61, 61, 73, 60, 62, 61].enumerated().map {
            MIDINote(pitch: $0.element, startTick: $0.offset * 240, durationTicks: 240)
        }
        func signs(_ flats: Bool) -> [String?] {
            ScoreMeasure(notes: notes, ticks: 0..<1920, meter: .common, preferFlats: flats)
                .events.filter { $0.id != nil }.map(\.accidental)
        }
        XCTAssertEqual(signs(false), ["♯", nil, "♯", "♮", nil, "♯"])
        XCTAssertEqual(signs(true), ["♭", nil, "♭", nil, "♮", "♭"])
        let chord = [MIDINote(pitch: 61, startTick: 0), MIDINote(pitch: 60, startTick: 0),
                     MIDINote(pitch: 60, startTick: 480)]
        let bar = ScoreMeasure(notes: chord, ticks: 0..<1920, meter: .common, preferFlats: false)
        XCTAssertEqual(bar.events.filter { $0.id != nil }.map(\.accidental), ["♮", "♯", "♮"])
    }

    func testCompoundBeatRestsTripletsAndHumanizedGateRemainExact() throws {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 1700, meter: MIDIMeter(6, 8))])
        let first = MIDINote(pitch: 65, startTick: 1700, durationTicks: 160)
        let human = MIDINote(pitch: 65, startTick: 2427, durationTicks: 471)
        let bar = ScoreMeasure(notes: [first, human], ticks: meter.range(ofBar: 1), meter: meter, preferFlats: false)
        let triplet = try XCTUnwrap(bar.events.first { $0.id == first.id })
        XCTAssertEqual(triplet.baseDuration, 240)
        XCTAssertTrue(triplet.triplet)
        let gate = try XCTUnwrap(bar.events.first { $0.id == human.id })
        XCTAssertEqual(gate.tick, 2427)
        XCTAssertEqual(gate.duration, 471)
        let rests = bar.events.filter { $0.id == nil && !$0.bass }
        XCTAssertEqual(rests.map(\.tick), [1860, 2420, 2898])
        XCTAssertEqual(rests.map(\.duration), [560, 7, 242])
        XCTAssertEqual(bar.events.filter(\.bass).map(\.duration), [1440])
        XCTAssertEqual(bar.events.filter { !$0.bass }.reduce(0) { $0 + $1.duration }, 1440)
    }

    func testEmptyRangeAndExclusiveEnd() {
        let notes = [MIDINote(pitch: 72, startTick: 1440), MIDINote(pitch: 59, startTick: 3840)]
        let empty = ScoreMeasure(notes: notes, ticks: 1920..<1920, meter: .common, preferFlats: false)
        XCTAssertTrue(empty.events.isEmpty)
        let bar = ScoreMeasure(notes: notes, ticks: 1920..<3840, meter: .common, preferFlats: false)
        XCTAssertEqual(bar.events.map(\.duration), [1920, 1920])
        XCTAssertTrue(bar.events.allSatisfy { $0.id == nil })
    }
}

extension ScoreMeasureTests {
    private func spoken(_ duration: Int) -> String {
        ScoreEvent(id: UUID(), pitch: 60, tick: 0, duration: duration, bass: false,
                   tiedFrom: false, tiedTo: false, muted: false).spokenDuration
    }

    func testSpokenValuesIncludeOrdinaryDottedAndTripletDurations() {
        let values = [(1920, "whole"), (960, "half"), (480, "quarter"), (240, "eighth"),
                      (120, "sixteenth"), (60, "thirty-second"), (30, "sixty-fourth")]
        for (base, unit) in values {
            let dotted = base * 3 / 2
            let triplet = base * 2 / 3
            XCTAssertEqual(spoken(base), "\(unit) note, \(base) ticks")
            XCTAssertEqual(spoken(dotted), "dotted \(unit) note, \(dotted) ticks")
            XCTAssertEqual(spoken(triplet), "\(unit) note triplet, \(triplet) ticks")
        }
    }

    func testSpokenDurationsDistinguishNotationFromActualTiming() {
        XCTAssertEqual(spoken(471), "notated quarter note, 471 ticks")
        XCTAssertEqual(spoken(359), "notated dotted eighth note, 359 ticks")
        XCTAssertEqual(spoken(1), "notated sixty-fourth note, 1 tick")
    }

    func testTiedFragmentsAnnounceTheirOwnLengths() {
        let note = MIDINote(pitch: 60, startTick: 1680, durationTicks: 720)
        let durations = [0..<1920, 1920..<3840].flatMap { span in
            ScoreMeasure(notes: [note], ticks: span, meter: .common, preferFlats: false)
                .events.filter { $0.id == note.id }.map(\.spokenDuration)
        }
        XCTAssertEqual(durations, ["eighth note, 240 ticks", "quarter note, 480 ticks"])
    }
}
