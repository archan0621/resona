import XCTest
@testable import Resona

final class ControlBarSettingsTests: XCTestCase {
    func testWidthAndPreferences() {
        for mode in PositionMode.allCases {
            let wide = BarLayout(width: 1600, items: BarItem.defaults, mode: mode)
            let narrow = BarLayout(width: 740, items: BarItem.defaults, mode: mode)
            for item in BarItem.allCases {
                XCTAssertTrue(wide.shows(item))
                XCTAssertFalse(narrow.shows(item))
            }
        }
        let layout = BarLayout(width: 1600, items: BarItem.volume.rawValue, mode: .beats)
        XCTAssertFalse(layout.shows(.volume))
        XCTAssertFalse(layout.shows(.output))
    }
}
