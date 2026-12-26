import XCTest
@testable import Resona

final class ControlBarOutputTests: XCTestCase {
    private func peak(_ left: Float, _ right: Float) -> StereoPeak {
        var result = StereoPeak()
        result.left = left
        result.right = right
        return result
    }

    func testStereoPeaksAreIndependentAcrossEnginesAndFrames() {
        var meter = ControlBarMeter()
        meter.sample(peak(0.3, 0.8), peak(0.7, 0.5), peak(0.6, 0.2))
        XCTAssertEqual(meter.live, peak(0.7, 0.8))
        XCTAssertFalse(meter.clipped)
        meter.sample(StereoPeak(), StereoPeak(), peak(1, 0.1))
        XCTAssertTrue(meter.clipped)
        meter.sample(peak(0.2, 0), StereoPeak(), StereoPeak())
        XCTAssertEqual(meter.held, peak(1, 0.8))
        meter.clear()
        XCTAssertFalse(meter.clipped)
        XCTAssertEqual(meter.live, peak(0.2, 0))
        XCTAssertEqual(meter.maximum, 0)
    }

    func testInvalidSamplesCannotPoisonPeaks() {
        var meter = ControlBarMeter()
        meter.sample(peak(.nan, -.infinity), peak(-1, .infinity), peak(0.1, 1.2))
        XCTAssertEqual(meter.held, peak(0.1, 1.2))
        XCTAssertTrue(meter.clipped)
    }

    func testMeterScaleAndOutputFader() {
        XCTAssertEqual(ControlBarMeter.fraction(0), 0)
        XCTAssertEqual(ControlBarMeter.fraction(0.001), 0)
        XCTAssertEqual(ControlBarMeter.fraction(0.1), 2.0 / 3, accuracy: 0.00001)
        XCTAssertEqual(ControlBarMeter.fraction(1.5), 1)
        XCTAssertEqual(ControlBarMeter.db(0.5), "-6.0")
        XCTAssertEqual(ControlBarMeter.db(0), "−∞")
        XCTAssertEqual(ControlBarMeter.volume(at: 0.5), 0.125)
        for volume: Float in [0, 0.001, 0.2, 0.75, 1] {
            let position = ControlBarMeter.position(for: volume)
            XCTAssertEqual(ControlBarMeter.volume(at: position), volume, accuracy: 0.000001)
        }
    }
}
