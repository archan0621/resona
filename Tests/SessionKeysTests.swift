import XCTest
@testable import Resona

final class SessionKeysTests: XCTestCase {
    private func render(_ settings: SessionSettings, fill: Bool = false,
                        ticks: Range<Int> = 0..<1920) -> [MIDINote] {
        let chord = MIDIChord(root: 3, quality: .minor9, bass: 10)
        return SessionKeys.notes(SessionPart(ticks: ticks, bar: 0..<1920, beat: 480,
                                             chord: chord, settings: settings, isFill: fill))
    }

    private func performance(_ notes: [MIDINote]) -> [[Int]] {
        notes.map { [$0.pitch, $0.startTick, $0.durationTicks, $0.velocity] }
    }

    func testEveryStyleRespectsInversionsChordExtensionsAndClippedMeter() throws {
        for style in [SessionStyle.pop, .rock, .soul, .electronic] {
            for quality in ChordQuality.allCases {
                var settings = SessionSettings(role: .keys)
                settings.style = style
                settings.intensity = 1
                settings.complexity = 1
                settings.fills = 1
                settings.swing = 1
                settings.variation = 7
                let chord = MIDIChord(root: 11, quality: quality, bass: 3)
                let part = SessionPart(ticks: 2207..<3253, bar: 1920..<3253, beat: 240,
                                       chord: chord, settings: settings, isFill: true)
                let notes = SessionKeys.notes(part)
                let initial = notes.filter { $0.startTick == 2207 }
                XCTAssertEqual(try XCTUnwrap(initial.first).pitch % 12, chord.bass)
                XCTAssertEqual(Set(initial.map { $0.pitch % 12 }), Set(chord.pitches.map { $0 % 12 }))
                let allowed = Set(chord.pitches.map { $0 % 12 })
                var releases = [Int: Int]()
                for note in notes {
                    XCTAssertTrue(allowed.contains(note.pitch % 12))
                    XCTAssertTrue((0...127).contains(note.pitch))
                    XCTAssertTrue((1...127).contains(note.velocity))
                    XCTAssertTrue(part.ticks.contains(note.startTick))
                    XCTAssertGreaterThan(note.durationTicks, 0)
                    XCTAssertGreaterThanOrEqual(note.startTick, releases[note.pitch, default: 0])
                    let end = note.startTick + note.durationTicks
                    XCTAssertLessThanOrEqual(end, part.ticks.upperBound)
                    releases[note.pitch] = end
                }
            }
        }
    }

    func testExpressionControlsChangeDynamicsDensityVoicingAndSwingDeterministically() {
        var settings = SessionSettings(role: .keys)
        settings.style = .pop
        settings.variation = 0
        settings.intensity = 0
        settings.complexity = 0
        settings.swing = 0
        let quiet = render(settings)
        settings.intensity = 1
        let loud = render(settings)
        XCTAssertEqual(quiet.map(\.startTick), loud.map(\.startTick))
        XCTAssertTrue(zip(quiet, loud).allSatisfy { $0.velocity < $1.velocity })
        settings.complexity = 1
        let dense = render(settings)
        XCTAssertGreaterThan(dense.count, loud.count)
        XCTAssertTrue(dense.contains { $0.startTick == 240 })
        settings.swing = 1
        let swung = render(settings)
        XCTAssertNotEqual(dense.map(\.startTick), swung.map(\.startTick))
        settings.variation = 7
        let variation = render(settings)
        XCTAssertNotEqual(performance(variation), performance(swung))
        XCTAssertEqual(performance(variation), performance(render(settings)))
        XCTAssertEqual(Set(variation.map(\.id)).count, variation.count)
    }

    func testFillRequiresFinalSegmentAndEnabledAmount() {
        var settings = SessionSettings(role: .keys)
        settings.style = .pop
        settings.complexity = 0
        settings.fills = 0
        XCTAssertEqual(performance(render(settings)), performance(render(settings, fill: true)))
        settings.fills = 1
        XCTAssertEqual(performance(render(settings, ticks: 0..<1780)),
                       performance(render(settings, fill: true, ticks: 0..<1780)))
        let filled = render(settings, fill: true)
        XCTAssertGreaterThan(filled.count, render(settings).count)
        XCTAssertTrue(filled.contains { $0.startTick >= 1440 })
        XCTAssertTrue(render(settings, ticks: 400..<400).isEmpty)
        let tiny = render(settings, ticks: 1919..<1920)
        XCTAssertFalse(tiny.isEmpty)
        XCTAssertTrue(tiny.allSatisfy { $0.startTick == 1919 && $0.durationTicks == 1 })
    }
}
