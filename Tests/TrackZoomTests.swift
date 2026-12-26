import XCTest
@testable import Resona

final class TrackZoomTests: XCTestCase {
    func testStepsMatchEditorShortcutsAndClampAtBothEnds() {
        XCTAssertEqual(TrackZoom.defaultHeight, 76)
        XCTAssertEqual(TrackZoom.adjusted(76, by: -1), 64)
        XCTAssertEqual(TrackZoom.adjusted(76, by: 1), 88)
        XCTAssertEqual(TrackZoom.adjusted(44, by: -1), 40)
        XCTAssertEqual(TrackZoom.adjusted(140, by: 1), 144)
        XCTAssertEqual(TrackZoom.adjusted(144, by: 1), 144)
        XCTAssertEqual(TrackZoom.adjusted(40, by: -1), 40)
    }

    func testFitUsesOnlyWholePointsWithoutClippingLastTrack() {
        XCTAssertEqual(TrackZoom.fitted(availableHeight: 383.75, trackCount: 5), 76)
        XCTAssertEqual(TrackZoom.fitted(availableHeight: 400, trackCount: 10), 40)
        XCTAssertEqual(TrackZoom.fitted(availableHeight: 400, trackCount: 11), 40)
        XCTAssertEqual(TrackZoom.fitted(availableHeight: 400, trackCount: 1), 144)
        XCTAssertNil(TrackZoom.fitted(availableHeight: 400, trackCount: 0))
        XCTAssertNil(TrackZoom.fitted(availableHeight: 0, trackCount: 4))
        XCTAssertNil(TrackZoom.fitted(availableHeight: .infinity, trackCount: 4))
    }

    func testSliderRoundTripsEveryHeightAndClampsPointerOutsideControl() {
        for point in 40...144 {
            let height = Double(point)
            XCTAssertEqual(TrackZoom.height(at: TrackZoom.fraction(height)), height)
        }
        XCTAssertEqual(TrackZoom.height(at: -0.2), 40)
        XCTAssertEqual(TrackZoom.height(at: 1.1), 144)
        XCTAssertEqual(TrackZoom.height(at: 0.5), 92)
    }
}
