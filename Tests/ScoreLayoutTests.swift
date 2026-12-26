import CoreGraphics
import XCTest
@testable import Resona

final class ScoreLayoutTests: XCTestCase {
    func testStaffLinesAndGapUseNearestPlayableNatural() {
        let pitches = [77, 74, 71, 67, 64, 60, 59, 57, 53, 50, 47, 43]
        let heights: [CGFloat] = [100, 110, 120, 130, 140, 150, 185, 190, 200, 210, 220, 230]
        for (pitch, y) in zip(pitches, heights) {
            XCTAssertEqual(ScoreLayout.y(pitch: pitch, preferFlats: false), y)
            XCTAssertEqual(ScoreLayout.pitch(y: y), pitch)
        }
        XCTAssertEqual(ScoreLayout.pitch(y: 167), 60)
        XCTAssertEqual(ScoreLayout.pitch(y: 168), 59)
        XCTAssertEqual(ScoreLayout.pitch(y: 102.6), 76)
        XCTAssertEqual(ScoreLayout.pitch(y: -100), 127)
        XCTAssertEqual(ScoreLayout.pitch(y: 400), 0)
    }

    func testEveryPitchMapsToItsSpelledNatural() {
        for pitch in 0...127 {
            let accidental = [1, 3, 6, 8, 10].contains(pitch % 12)
            for flats in [false, true] {
                let y = ScoreLayout.y(pitch: pitch, preferFlats: flats)
                let expected = accidental ? pitch + (flats ? 1 : -1) : pitch
                XCTAssertEqual(ScoreLayout.pitch(y: y), expected)
            }
        }
    }

    func testLedgerLinesExtendFromTheStaffOnlyThroughTheNotehead() {
        XCTAssertEqual(ScoreLayout.ledgerLines(pitch: 60, preferFlats: false), [150])
        XCTAssertEqual(ScoreLayout.ledgerLines(pitch: 61, preferFlats: false), [150])
        XCTAssertEqual(ScoreLayout.ledgerLines(pitch: 61, preferFlats: true), [])
        XCTAssertEqual(ScoreLayout.ledgerLines(pitch: 59, preferFlats: true), [])
        XCTAssertEqual(ScoreLayout.ledgerLines(pitch: 79, preferFlats: false), [])
        XCTAssertEqual(ScoreLayout.ledgerLines(pitch: 84, preferFlats: false), [90, 80])
        XCTAssertEqual(ScoreLayout.ledgerLines(pitch: 41, preferFlats: true), [])
        XCTAssertEqual(ScoreLayout.ledgerLines(pitch: 36, preferFlats: true), [240, 250])
    }

    func testMeasureConversionRespectsMarginsAndPartialFinalDivision() {
        let ticks = 1033..<1734
        for width: CGFloat in [260, 437.5, 812] {
            XCTAssertEqual(ScoreLayout.x(tick: 0, ticks: ticks, width: width), 82)
            XCTAssertEqual(ScoreLayout.x(tick: 2000, ticks: ticks, width: width), width - 20)
            for tick in stride(from: ticks.lowerBound, to: ticks.upperBound, by: 120) {
                let x = ScoreLayout.x(tick: tick, ticks: ticks, width: width)
                XCTAssertEqual(ScoreLayout.tick(x: x, ticks: ticks, width: width, division: 120), tick)
            }
            XCTAssertEqual(ScoreLayout.tick(x: -10, ticks: ticks, width: width, division: 120), 1033)
            XCTAssertEqual(ScoreLayout.tick(x: width, ticks: ticks, width: width, division: 120), 1633)
        }
    }

    func testNearestDivisionAndDegenerateMeasures() {
        let ticks = 1920..<3840
        XCTAssertEqual(ScoreLayout.tick(x: 141, ticks: ticks, width: 2022, division: 120), 1920)
        XCTAssertEqual(ScoreLayout.tick(x: 143, ticks: ticks, width: 2022, division: 120), 2040)
        XCTAssertEqual(ScoreLayout.tick(x: 2002, ticks: ticks, width: 2022, division: 120), 3720)
        XCTAssertEqual(ScoreLayout.tick(x: 2002, ticks: ticks, width: 2022, division: 0), 3839)
        XCTAssertEqual(ScoreLayout.tick(x: 88, ticks: ticks, width: 90, division: 120), 1920)
        XCTAssertEqual(ScoreLayout.tick(x: 150, ticks: 99..<99, width: 300, division: 120), 99)
    }
}
