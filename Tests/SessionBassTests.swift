import XCTest
@testable import Resona

final class SessionBassTests: XCTestCase {
    private func part(_ settings: SessionSettings, ticks: Range<Int> = 1920..<3840,
                      fill: Bool = false) -> SessionPart {
        SessionPart(ticks: ticks, bar: 1920..<3840, beat: 480,
                    chord: MIDIChord(root: 0, quality: .minor7, bass: 2), settings: settings, isFill: fill)
    }

    private func performance(_ part: SessionPart) -> [[Int]] {
        SessionBass.notes(part).map { [$0.startTick, $0.pitch, $0.durationTicks, $0.velocity] }
    }

    func testClippedSlashChordAnchorsAndStaysMonophonic() throws {
        var settings = SessionSettings()
        settings.complexity = 1
        settings.swing = 1
        settings.fills = 1
        for style in [SessionStyle.pop, .rock, .soul, .electronic] {
            settings.style = style
            for variation in 0..<8 {
                settings.variation = variation
                let excerpt = part(settings, ticks: 2093..<3695, fill: true)
                let notes = SessionBass.notes(excerpt)
                let first = try XCTUnwrap(notes.first)
                XCTAssertEqual(first.startTick, 2093)
                XCTAssertEqual(first.pitch % 12, 2)
                var cursor = 2093
                for note in notes {
                    XCTAssertGreaterThanOrEqual(note.startTick, cursor)
                    XCTAssertTrue((28...51).contains(note.pitch))
                    XCTAssertTrue([0, 2, 3, 7, 10].contains(note.pitch % 12))
                    XCTAssertTrue((1...127).contains(note.velocity))
                    XCTAssertGreaterThan(note.durationTicks, 0)
                    cursor = note.startTick + note.durationTicks
                    XCTAssertLessThanOrEqual(cursor, 3695)
                }
                XCTAssertEqual(performance(excerpt), performance(part(settings, ticks: excerpt.ticks)))
            }
        }
    }

    func testVariationDensityAndDynamicsAreRepeatable() throws {
        var settings = SessionSettings()
        settings.style = .pop
        settings.variation = 0
        settings.complexity = 0
        settings.intensity = 0
        let quiet = SessionBass.notes(part(settings))
        settings.complexity = 1
        settings.intensity = 1
        let strong = SessionBass.notes(part(settings))
        XCTAssertGreaterThan(strong.count, quiet.count)
        XCTAssertGreaterThan(try XCTUnwrap(strong.first).velocity, try XCTUnwrap(quiet.first).velocity)
        var performances = Set<[[Int]]>()
        for variation in 0..<8 {
            settings.variation = variation
            let pattern = performance(part(settings))
            XCTAssertEqual(pattern, performance(part(settings)))
            performances.insert(pattern)
        }
        XCTAssertEqual(performances.count, 8)
    }

    func testSwingAndFillStayOnTheBarGrid() {
        var settings = SessionSettings()
        settings.style = .rock
        settings.complexity = 0.5
        settings.swing = 0.5
        settings.fills = 0
        let plain = part(settings)
        XCTAssertTrue(SessionBass.notes(plain).contains { $0.startTick == plain.swung(2160) })
        XCTAssertEqual(performance(plain), performance(part(settings, fill: true)))
        settings.fills = 1
        let fill = part(settings, fill: true)
        XCTAssertGreaterThan(performance(fill).count, performance(plain).count)
        XCTAssertEqual(performance(fill).filter { $0[0] < 3360 }, performance(plain).filter { $0[0] < 3360 })
    }

    func testSingleTickAndEmptyRanges() {
        let settings = SessionSettings()
        XCTAssertEqual(SessionBass.notes(part(settings, ticks: 3839..<3840)).map(\.durationTicks), [1])
        XCTAssertTrue(SessionBass.notes(part(settings, ticks: 1920..<1920)).isEmpty)
    }
}
