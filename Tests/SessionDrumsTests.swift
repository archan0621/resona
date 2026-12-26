import XCTest
@testable import Resona

final class SessionDrumsTests: XCTestCase {
    private func generate(_ settings: SessionSettings, ticks: Range<Int> = 0..<1920,
                          bar: Range<Int> = 0..<1920, beat: Int = 480, fill: Bool = false) -> [MIDINote] {
        SessionDrums.notes(SessionPart(ticks: ticks, bar: bar, beat: beat,
                                      chord: MIDIChord(root: 0, quality: .major, bass: 0),
                                      settings: settings, isFill: fill))
    }

    private func pattern(_ notes: [MIDINote]) -> [[Int]] {
        notes.map { [$0.startTick, $0.pitch, $0.velocity] }
    }

    func testStylesAndEightVariationsAreRepeatable() {
        var styles = Set<[[Int]]>()
        for style in SessionStyle.allCases {
            var settings = SessionSettings()
            settings.style = style
            styles.insert(pattern(generate(settings)))
            var variations = Set<[[Int]]>()
            for variation in 0..<8 {
                settings.variation = variation
                let events = pattern(generate(settings))
                XCTAssertEqual(events, pattern(generate(settings)))
                variations.insert(events)
            }
            XCTAssertEqual(variations.count, 8, style.rawValue)
        }
        XCTAssertEqual(styles.count, 4)
    }

    func testIntensityChangesDynamicsAndComplexityAddsHits() {
        for style in SessionStyle.allCases {
            var settings = SessionSettings()
            settings.style = style
            settings.complexity = 0
            settings.intensity = 0
            let quiet = generate(settings)
            settings.intensity = 1
            let loud = generate(settings)
            XCTAssertEqual(quiet.map(\.pitch), loud.map(\.pitch))
            XCTAssertTrue(zip(quiet, loud).allSatisfy { a, b in a.velocity < b.velocity })
            settings.complexity = 1
            XCTAssertGreaterThan(generate(settings).count, loud.count)
        }
    }

    func testElectronicBeatAndSwungOffbeat() {
        var settings = SessionSettings()
        settings.style = .electronic
        settings.complexity = 0
        settings.swing = 1
        let events = generate(settings)
        XCTAssertEqual(events.filter { $0.pitch == 36 }.map(\.startTick), [0, 480, 960, 1440])
        XCTAssertEqual(events.filter { $0.pitch == 39 }.map(\.startTick), [480, 1440])
        XCTAssertEqual(events.filter { $0.pitch == 46 }.map(\.startTick), [320, 800, 1280, 1760])
    }

    func testClippingRetainsBarPhaseAndNeverAddsAnEarlyFill() {
        var settings = SessionSettings()
        settings.complexity = 1
        settings.swing = 1
        settings.fills = 1
        let range = 317..<1789
        let all = generate(settings)
        let clipped = generate(settings, ticks: range, fill: true)
        XCTAssertEqual(pattern(clipped), pattern(all.filter { range.contains($0.startTick) }))
        XCTAssertTrue(clipped.allSatisfy { $0.startTick + $0.durationTicks <= range.upperBound })
        XCTAssertTrue(generate(settings, ticks: 90..<90).isEmpty)
        let fill = generate(settings, fill: true)
        XCTAssertTrue(fill.contains { [41, 45, 48].contains($0.pitch) })
        XCTAssertEqual(pattern(fill.filter { $0.startTick <= 1440 }), pattern(all.filter { $0.startTick <= 1440 }))
        settings.fills = 0
        XCTAssertEqual(pattern(generate(settings, fill: true)), pattern(all))
    }

    func testCompoundAndOddMetersUseValidKitKeysAndNonOverlappingGates() {
        for style in SessionStyle.allCases {
            var settings = SessionSettings()
            settings.style = style
            settings.swing = 1
            settings.complexity = 1
            settings.intensity = 1
            settings.fills = 1
            for (beat, length) in [(720, 1440), (240, 1680), (120, 601), (480, 1)] {
                let bar = 301..<(301 + length)
                let notes = generate(settings, ticks: bar, bar: bar, beat: beat, fill: true)
                XCTAssertTrue(notes.contains { $0.pitch == 36 && $0.startTick == 301 })
                var ends = [Int: Int]()
                for note in notes {
                    XCTAssertNotNil(MIDIPitchSplit.drumName(note.pitch))
                    XCTAssertTrue((1...127).contains(note.velocity))
                    XCTAssertGreaterThanOrEqual(note.startTick, ends[note.pitch] ?? bar.lowerBound)
                    XCTAssertGreaterThan(note.durationTicks, 0)
                    let end = note.startTick + note.durationTicks
                    XCTAssertLessThanOrEqual(end, bar.upperBound)
                    ends[note.pitch] = end
                }
            }
        }
    }
}
