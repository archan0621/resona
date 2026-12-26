import SwiftUI
import XCTest
@testable import Resona

final class TrackColorsTests: XCTestCase {
    func testPaletteIdentifiersAndSwatchesAreDistinct() throws {
        let tags = TrackColor.allCases
        XCTAssertEqual(Set(tags.map(\.title)).count, tags.count)
        XCTAssertEqual(Set(tags.map(\.color)).count, tags.count)
        XCTAssertEqual(try JSONDecoder().decode([TrackColor].self, from: JSONEncoder().encode(tags)), tags)
        XCTAssertThrowsError(try JSONDecoder().decode(TrackColor.self, from: Data("\"unknown\"".utf8)))
    }

    func testLegacyProjectsOmitTrackColorsAndCannotHideNewColorMetadata() throws {
        var song = MIDIComposition()
        song.stems = [AudioStem(name: "Guide", bookmark: Data([1]), scoped: false, rate: 48000,
                                frames: 48000, peaks: Data([0]), regions: [])]
        let legacy = try MIDIProject(song).data()
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("trackColor"))
        let restored = try MIDIProject.read(legacy).composition
        XCTAssertNil(restored.current.trackColor)
        XCTAssertNil(restored.stems[0].trackColor)
        for mask in 1...3 {
            var colored = song
            if mask & 1 != 0 { colored.current.trackColor = .indigo }
            if mask & 2 != 0 { colored.stems[0].trackColor = .gold }
            XCTAssertTrue(colored.stems[0].matchesTimeline(song.stems[0]))
            let data = try MIDIProject(colored).data()
            XCTAssertEqual(try MIDIProject.read(data).composition, colored)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(json["version"] as? Int, 16)
            for version in [3, 15] {
                json["version"] = version
                let bad = try JSONSerialization.data(withJSONObject: json)
                XCTAssertThrowsError(try MIDIProject.read(bad))
            }
        }
    }

    @MainActor
    func testDuplicatedTrackKeepsItsOwnColorAndUndoDoesNotAffectNotes() {
        var song = MIDIComposition(notes: [MIDINote(pitch: 60, startTick: 0)])
        song.current.trackColor = .teal
        song.duplicateTrack(0)
        XCTAssertEqual(song.current.trackColor, .teal)
        let workspace = MIDIWorkspace(song)
        let undo = UndoManager()
        undo.groupsByEvent = false
        workspace.undoManager = undo
        undo.beginUndoGrouping()
        workspace.composition.current.trackColor = nil
        undo.endUndoGrouping()
        XCTAssertEqual(workspace.composition.tracks.first?.trackColor, .teal)
        XCTAssertNil(workspace.composition.current.trackColor)
        undo.undo()
        XCTAssertEqual(workspace.composition, song)
        undo.redo()
        XCTAssertNil(workspace.composition.current.trackColor)
        XCTAssertEqual(workspace.composition.current.notes, song.current.notes)
    }
}
