import XCTest
@testable import Resona

final class SessionProjectTests: XCTestCase {
    private let settings = SessionSettings(intensity: 0.8, complexity: 0.75, fills: 0.4,
                                           swing: 0.3, variation: 5, style: .soul, role: .drums)

    private func committedSong() throws -> MIDIComposition {
        var song = MIDIComposition(bars: 4)
        song.projectNotes = "Alternate take"
        let arrangement = SessionArrangement(ticks: 1920..<5760, meter: song.meter,
                                             chords: song.chords, settings: settings)
        let notes = arrangement.generate()
        XCTAssertTrue(song.commitSession(arrangement, notes: notes, replace: false))
        return song
    }

    func testCommittedRecipeSurvivesSaveAndRejectsOlderVersionTags() throws {
        var song = try committedSong()
        let session = song.active
        song.active = 0
        let data = try MIDIProject(song).data()
        let restored = try MIDIProject.read(data).composition
        XCTAssertEqual(restored, song)
        XCTAssertEqual(restored.tracks[session].session, settings)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 18)
        json["version"] = 17
        let outdated = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try MIDIProject.read(outdated))
    }

    func testEditingNotesDetachesRecipeAndRetainsEarlierProjectFeatures() throws {
        var song = try committedSong()
        song.current.volume = 0.65
        XCTAssertEqual(song.current.session, settings)
        let note = try XCTUnwrap(song.notes.first)
        song.notes[0].velocity = note.velocity == 127 ? 126 : note.velocity + 1
        XCTAssertNil(song.current.session)
        let data = try MIDIProject(song).data()
        XCTAssertEqual(try MIDIProject.read(data).composition, song)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 17)
        json["version"] = 18
        let stale = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try MIDIProject.read(stale))
    }

    func testInvalidSettingsRejectedOnReadAndWrite() throws {
        var song = try committedSong()
        for invalid in [SessionSettings(intensity: -0.01), SessionSettings(complexity: 1.01),
                        SessionSettings(fills: -1), SessionSettings(swing: 2), SessionSettings(variation: 8)] {
            song.current.session = invalid
            let project = MIDIProject(song)
            XCTAssertThrowsError(try project.data())
            let unvalidated = try JSONEncoder().encode(project)
            XCTAssertThrowsError(try MIDIProject.read(unvalidated))
        }
    }
}
