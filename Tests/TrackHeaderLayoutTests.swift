import XCTest
@testable import Resona

final class TrackHeaderLayoutTests: XCTestCase {
    func testCompactWindowPreservesTimeline() {
        XCTAssertEqual(TrackHeaderLayout.width(preferred: 320, available: 740), 260)
        XCTAssertEqual(TrackHeaderLayout.width(preferred: 320, available: 1280), 320)
        XCTAssertEqual(TrackHeaderLayout.width(preferred: 500, available: 1280), 380)
        XCTAssertEqual(TrackHeaderLayout.width(preferred: -1, available: 740), 185)
        XCTAssertEqual(TrackHeaderLayout.width(preferred: .nan, available: 1280), 260)
    }
}
