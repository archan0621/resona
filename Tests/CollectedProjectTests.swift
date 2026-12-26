import AVFoundation
import XCTest
@testable import Resona

@MainActor
final class CollectedProjectTests: XCTestCase {
    private let manager = FileManager.default

    private func directory() throws -> URL {
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func fixture(at url: URL) throws -> MIDIComposition {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
        pcm.frameLength = pcm.frameCapacity
        for c in 0..<2 { pcm.floatChannelData![c].update(repeating: 0.25, count: 44100) }
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: pcm)
        }
        var song = MIDIComposition(bpm: 120, bars: 4, notes: [.init(pitch: 55, startTick: 0)])
        var first = try AudioStem.read(url, at: 120)
        first.regions[0].firstFrame = 3000
        first.regions[0].envelope = AudioEnvelope(gainDB: -3, fadeIn: 3000..<6000)
        first.pan = -0.5
        let second = try AudioStem.read(url, at: 1440)
        try song.addStems([first, second])
        return song
    }

    private func assertRejected(_ folder: URL, line: UInt = #line) async {
        do {
            _ = try await CollectedProject.open(folder)
            XCTFail("Opened an invalid collection", line: line)
        } catch { }
    }

    func testPortableCopyUsesOnlyCollectedMediaAfterMoveAndDeduplicatesSources() async throws {
        let parent = try directory()
        let audio = parent.appendingPathComponent("Source.wav")
        var song = try fixture(at: audio)
        let (_, patches) = try SoundBankSource.open(MIDIInstrument.soundBank)
        let patch = try XCTUnwrap(patches.first { !$0.drums && $0.bank == 0 })
        patch.apply(to: &song.current)
        var other = MIDITrack()
        patch.apply(to: &other)
        song.tracks.append(other)
        let folder = try await CollectedProject.export(song, title: "../Song:Take", into: parent)
        XCTAssertEqual(folder.deletingLastPathComponent().standardizedFileURL.path, parent.standardizedFileURL.path)
        let contents = try manager.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(contents.filter { $0.hasSuffix(".wav") }.count, 1)
        XCTAssertEqual(contents.filter { $0.hasSuffix(".dls") }.count, 1)
        let text = try String(contentsOf: folder.appendingPathComponent(CollectedProject.manifestName), encoding: .utf8)
        XCTAssertFalse(text.contains(song.stems[0].bookmark.base64EncodedString()))
        let moved = parent.appendingPathComponent("Moved", isDirectory: true)
        try manager.moveItem(at: folder, to: moved)
        try manager.removeItem(at: audio)
        let restored = try await CollectedProject.open(moved)
        XCTAssertEqual(restored.stems.map(\.regions), song.stems.map(\.regions))
        XCTAssertEqual(restored.stems[0].pan, -0.5)
        XCTAssertEqual(restored.stems[0].name, "Source.wav")
        XCTAssertEqual(restored.stems[0].bookmark, restored.stems[1].bookmark)
        for stem in restored.stems {
            let url = try stem.open().url
            XCTAssertEqual(url.deletingLastPathComponent().resolvingSymlinksInPath().path,
                           moved.resolvingSymlinksInPath().path)
        }
        XCTAssertEqual(restored.tracks.map(\.id), song.tracks.map(\.id))
        XCTAssertEqual(restored.tracks.map(\.notes), song.tracks.map(\.notes))
        let bank = try XCTUnwrap(restored.current.customPatch?.source)
        XCTAssertEqual(bank.id, song.current.customPatch?.source.id)
        XCTAssertEqual(try bank.resolve().deletingLastPathComponent().resolvingSymlinksInPath().path,
                       moved.resolvingSymlinksInPath().path)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(restored).data()).composition, restored)
    }

    func testNoOverwriteAndFailedCollectionCleansStaging() async throws {
        let parent = try directory()
        let song = MIDIComposition()
        let first = try await CollectedProject.export(song, title: "Mix", into: parent)
        let second = try await CollectedProject.export(song, title: "Mix", into: parent)
        XCTAssertNotEqual(first.path, second.path)
        let reopened = try await CollectedProject.open(first)
        XCTAssertEqual(reopened, song)
        let source = parent.appendingPathComponent("Lost.wav")
        let broken = try fixture(at: source)
        try manager.removeItem(at: source)
        do {
            _ = try await CollectedProject.export(broken, title: "Bad", into: parent)
            XCTFail("Missing file was not reported")
        } catch { }
        let task = Task { try await CollectedProject.export(song, title: "Cancelled", into: parent) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled collection was published")
        } catch is CancellationError { }
        XCTAssertEqual(Set(try manager.contentsOfDirectory(atPath: parent.path)),
                       [first.lastPathComponent, second.lastPathComponent])
    }

    func testRejectsTraversalSymlinksAndChangedMedia() async throws {
        let parent = try directory()
        let source = parent.appendingPathComponent("Source.wav")
        let song = try fixture(at: source)
        let folder = try await CollectedProject.export(song, title: "Song", into: parent)
        let url = folder.appendingPathComponent(CollectedProject.manifestName)
        let name = try XCTUnwrap(manager.contentsOfDirectory(atPath: folder.path).first { $0.hasSuffix(".wav") })
        let file = folder.appendingPathComponent(name)
        let saved = try String(contentsOf: url, encoding: .utf8)
        let traversal = "../Source.wav"
        let tampered = saved.replacingOccurrences(of: name, with: traversal)
            .replacingOccurrences(of: Data(name.utf8).base64EncodedString(),
                                  with: Data(traversal.utf8).base64EncodedString())
        try tampered.write(to: url, atomically: true, encoding: .utf8)
        await assertRejected(folder)
        try saved.write(to: url, atomically: true, encoding: .utf8)
        try manager.removeItem(at: file)
        try manager.createSymbolicLink(at: file, withDestinationURL: source)
        await assertRejected(folder)
        try manager.removeItem(at: file)
        await assertRejected(folder)
        var bytes = try Data(contentsOf: source)
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: file)
        await assertRejected(folder)
        try manager.removeItem(at: file)
        try manager.copyItem(at: source, to: file)
        let external = parent.appendingPathComponent("Outside.json")
        try manager.moveItem(at: url, to: external)
        try manager.createSymbolicLink(at: url, withDestinationURL: external)
        await assertRejected(folder)
    }
}
