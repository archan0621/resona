import XCTest
@testable import Resona

final class ProjectHistoryTests: XCTestCase {
    @MainActor
    func testSaveRetainsPriorDocumentAndRejectsDiskConflicts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = ProjectHistory(root: root.appendingPathComponent("history"))
        let session = MIDIProjectSession()
        let file = root.appendingPathComponent("Song.resona")
        var song = MIDIComposition(notes: [.init(pitch: 44, startTick: 100)])
        let initial = song
        try session.write(song, to: file, replacing: true, history: history)
        try session.write(song, to: file, replacing: false, history: history)
        XCTAssertTrue(try history.entries(for: file).isEmpty)
        song.notes[0].velocity = 45
        try session.write(song, to: file, replacing: false, history: history)
        let entry = try XCTUnwrap(history.entries(for: file).first)
        XCTAssertEqual(try MIDIProject.read(Data(contentsOf: entry.id)).composition, initial)
        XCTAssertEqual(try MIDIProject.read(Data(contentsOf: file)).composition, song)
        try Data("external".utf8).write(to: file)
        XCTAssertThrowsError(try session.write(initial, to: file, replacing: false, history: history))
        XCTAssertEqual(try history.entries(for: file).count, 1)
        XCTAssertEqual(try Data(contentsOf: file), Data("external".utf8))
    }

    func testRotationIsLocalAndLeavesUnrelatedFilesAlone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let history = ProjectHistory(root: root)
        let file = root.appendingPathComponent("A/Song.resona")
        let other = root.appendingPathComponent("B/Song.resona")
        try history.archive(Data([1]), for: other)
        let folder = history.directory(file)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let unrelated = folder.appendingPathComponent("mine.resona")
        try Data([7]).write(to: unrelated)
        for byte in UInt8(1)...15 { try history.archive(Data([byte]), for: file) }
        XCTAssertEqual(try history.entries(for: file).count, 10)
        XCTAssertEqual(try history.entries(for: other).count, 1)
        XCTAssertEqual(try Data(contentsOf: unrelated), Data([7]))
    }
}
