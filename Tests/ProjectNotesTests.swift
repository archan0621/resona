import XCTest
@testable import Resona

final class ProjectNotesTests: XCTestCase {
    func testNotesFollowAudioSelectionAndPersistIndependently() throws {
        var song = MIDIComposition()
        song.current.trackColor = .mint
        let region = AudioRegion(startTick: 0, firstFrame: 0, endFrame: 48000)
        song.stems = [AudioStem(name: "Voice", bookmark: Data([1]), scoped: false,
                                rate: 48000, frames: 48000, peaks: Data([1]), regions: [region])]
        let initial = song
        let midi = ProjectNotesTarget.track(in: song, audioSelection: nil)
        let audio = ProjectNotesTarget.track(in: song, audioSelection: region.id)
        XCTAssertEqual(midi, .midi(song.current.id))
        XCTAssertEqual(audio, .audio(song.stems[0].id))
        let targets = [ProjectNotesTarget.project, midi, audio]
        let messages = ["Session\n  Take 3 🎙️", "  첫 마디\n", "Breath before chorus"]
        for i in targets.indices {
            targets[i].write(messages[i], to: &song)
            let data = try MIDIProject(song).data()
            let restored = try MIDIProject.read(data).composition
            XCTAssertEqual(restored, song)
            XCTAssertEqual(targets[i].text(in: restored), messages[i])
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(json["version"] as? Int, 17)
            json["version"] = 16
            XCTAssertThrowsError(try MIDIProject.read(JSONSerialization.data(withJSONObject: json)))
            targets[i].write("", to: &song)
            XCTAssertEqual(song, initial)
        }
        for i in targets.indices { targets[i].write(messages[i], to: &song) }
        let restored = try MIDIProject.read(MIDIProject(song).data()).composition
        XCTAssertEqual(targets.map { $0.text(in: restored) }, messages)
        XCTAssertTrue(restored.stems[0].matchesTimeline(initial.stems[0]))
        XCTAssertEqual(song.midiData(), initial.midiData())
    }

    func testRemovedOrReorderedTracksDoNotRedirectPendingEdits() {
        var song = MIDIComposition()
        let first = ProjectNotesTarget.track(in: song, audioSelection: nil)
        first.write("First", to: &song)
        song.duplicateTrack(0)
        let copy = ProjectNotesTarget.track(in: song, audioSelection: nil)
        XCTAssertNotEqual(first, copy)
        XCTAssertEqual(copy.text(in: song), "First")
        song.tracks.swapAt(0, 1)
        first.write("Original", to: &song)
        XCTAssertEqual(song.tracks.map(\.trackNotes), ["First", "Original"])
        song.deleteTrack(1)
        first.write("Stale", to: &song)
        XCTAssertEqual(song.current.trackNotes, "First")
        XCTAssertEqual(first.text(in: song), "")
    }

    @MainActor
    func testProjectOnlyTypingCreatesOneUndoAndEmptyNotesKeepLegacyFormat() throws {
        let initial = MIDIComposition()
        let session = MIDIProjectSession()
        let workspace = MIDIWorkspace(initial)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        let legacy = try MIDIProject(initial).data()
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("projectNotes"))
        XCTAssertEqual(try MIDIProject.read(legacy).composition, initial)
        XCTAssertFalse(session.hasChanges(initial))
        manager.beginUndoGrouping()
        workspace.editing(true)
        workspace.composition.projectNotes = "Test"
        workspace.composition.projectNotes = "Test 2"
        workspace.editing(false)
        manager.endUndoGrouping()
        XCTAssertTrue(session.hasChanges(workspace.composition))
        manager.undo()
        XCTAssertEqual(workspace.composition, initial)
        XCTAssertFalse(manager.canUndo)
        manager.redo()
        XCTAssertEqual(workspace.composition.projectNotes, "Test 2")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".resona")
        defer { try? FileManager.default.removeItem(at: file) }
        try session.write(workspace.composition, to: file, replacing: true)
        XCTAssertFalse(session.hasChanges(workspace.composition))
        manager.undo()
        XCTAssertTrue(session.hasChanges(workspace.composition))
    }
}
