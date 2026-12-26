import XCTest
@testable import Resona

final class MediaBrowserTests: XCTestCase {
    func testRoutesMIDIAndAudioSeparately() {
        for name in ["Sequence.MID", "Sequence.midi"] {
            XCTAssertTrue(MediaBrowser.isMIDI(URL(fileURLWithPath: name)))
        }
        for name in ["Sample.WAV", "Cue.aiff", "Song.mp3", "Clip.m4a"] {
            XCTAssertEqual(BrowserMediaItem.fileKind(URL(fileURLWithPath: name)), .audio)
        }
        XCTAssertNil(BrowserMediaItem.fileKind(URL(fileURLWithPath: "Track.txt")))
    }

    func testListsSingleFolderWithNaturalOrderingAndLocalizedSearch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let nested = directory.appendingPathComponent("Samples")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["Bass 10.mid", "Bass 2.WAV", ".hidden.mid", "readme.txt", "Samples/Child.wav"] {
            try Data([1, 2]).write(to: directory.appendingPathComponent(name))
        }
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("Back"), withDestinationURL: directory)
        let items = try BrowserMediaItem.contents(directory)
        XCTAssertEqual(items.map(\.name), ["Samples", "Bass 2.WAV", "Bass 10.mid"])
        XCTAssertEqual(items.map(\.kind), [.folder, .audio, .midi])
        XCTAssertEqual(items.filter { $0.matches("  wav  BASS ") }.map(\.size), [2])
        XCTAssertEqual(try BrowserMediaItem.contents(nested).map(\.name), ["Child.wav"])
    }
}
