import XCTest
@testable import Resona

final class QuickHelpPaneTests: XCTestCase {
    func testRecordingTakesPrecedenceOverPlaybackAndSelection() {
        var song = MIDIComposition()
        song.current.rename("Lead")
        let topic = QuickHelpTopic(song: song, notes: [UUID()], regions: 1, range: 0..<480,
                                   audio: true, recording: true, playing: true)
        XCTAssertEqual(topic.kind, .recording)
        XCTAssertEqual(topic.subtitle, "Lead")
        XCTAssertTrue(topic.hints.contains { $0.action == "Finish" })
        XCTAssertFalse(topic.hints.contains { $0.action == "Export" })
    }

    func testPlaybackRetainsEditingHelpForSelectedNotes() {
        let song = MIDIComposition()
        let idle = QuickHelpTopic(song: song, notes: [UUID(), UUID()])
        let playing = QuickHelpTopic(song: song, notes: [UUID(), UUID()], playing: true)
        XCTAssertEqual(playing.kind, .notes)
        XCTAssertEqual(playing.title, "2 MIDI Notes")
        XCTAssertEqual(playing.hints.first?.action, "Space")
        XCTAssertEqual(Array(playing.hints.dropFirst()), idle.hints)
        XCTAssertEqual(QuickHelpTopic(song: song, playing: true).kind, .playback)
    }

    func testSelectionScopesUseMatchingActions() {
        let song = MIDIComposition(meter: MIDIMeter(3, 4))
        let single = QuickHelpTopic(song: song, regions: 1)
        let group = QuickHelpTopic(song: song, regions: 2)
        XCTAssertTrue(single.hints.contains { $0.action == "Resize" })
        XCTAssertTrue(group.hints.contains { $0.action == "⌘J" })
        XCTAssertEqual(group.kind, .regions)
        let time = QuickHelpTopic(song: song, notes: [UUID()], range: 480..<1440)
        XCTAssertEqual(time.kind, .range)
        XCTAssertEqual(time.subtitle, "1.2 → 2.1")
        XCTAssertEqual(QuickHelpTopic(song: song, range: 0..<0).kind, .track)
        XCTAssertEqual(QuickHelpTopic(song: song, audio: true).kind, .audio)
    }

    func testTrackHelpRespondsToMixAndContent() {
        var song = MIDIComposition()
        XCTAssertTrue(QuickHelpTopic(song: song).hints.contains { $0.action == "Draw tool" })
        song.current.drums = true
        song.notes = [.init(pitch: 36, startTick: 0)]
        song.tracks.append(MIDITrack(solo: true))
        let topic = QuickHelpTopic(song: song)
        XCTAssertEqual(topic.hints.first?.action, "Solo active")
        XCTAssertTrue(topic.hints.contains { $0.action == "Separate drums" })
        song.current.muted = true
        XCTAssertEqual(QuickHelpTopic(song: song).hints.first?.action, "Muted")
    }
}
