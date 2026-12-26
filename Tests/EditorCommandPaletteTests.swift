import XCTest
@testable import Resona

final class EditorCommandPaletteTests: XCTestCase {
    private let commands = [
        EditorCommand(id: "all", title: "Select All", category: "Edit", keywords: "전체 선택", shortcut: "⌘A"),
        EditorCommand(id: "notes", title: "Select Notes", category: "MIDI", keywords: "음표 선택",
                      disabledReason: "Add a note first"),
        EditorCommand(id: "select", title: "Select", category: "Edit")
    ]

    func testSearchCombinesCategoriesAndNormalizedKoreanTokens() {
        for query in ["  Midi   선택 ", "음표선택", "음표".decomposedStringWithCanonicalMapping] {
            let matches = EditorCommand.results(commands, query: query, recent: [])
            XCTAssertEqual(matches.map(\.id), ["notes"])
            XCTAssertEqual(matches.first?.disabledReason, "Add a note first")
        }
        XCTAssertEqual(EditorCommand.results(commands, query: "⌘a", recent: []).map(\.id), ["all"])
        XCTAssertTrue(EditorCommand.results(commands, query: "missing", recent: []).isEmpty)
    }

    func testExactTitleOutranksRecentAndHistoryIsBounded() {
        let recent = EditorCommand.recording("notes", in: ["old", "notes", "all", "a", "b", "c", "d"])
        XCTAssertEqual(recent, ["notes", "old", "all", "a", "b", "c"])
        XCTAssertEqual(EditorCommand.results(commands, query: " ", recent: recent).map(\.id), ["notes", "all", "select"])
        XCTAssertEqual(EditorCommand.results(commands, query: "SELECT", recent: recent).map(\.id), ["select", "notes", "all"])
    }

    func testNavigationWrapsAndHandlesEmptyResults() {
        XCTAssertEqual(EditorCommand.move("all", by: -1, in: commands), "select")
        XCTAssertEqual(EditorCommand.move("select", by: 1, in: commands), "all")
        XCTAssertNil(EditorCommand.move("all", by: 1, in: []))
    }
}
