import AVFoundation
import XCTest
@testable import Resona

final class SoundBankTests: XCTestCase {
    func testBankVoicesStayDistinctAndLoadFromProjectAndExcerpt() throws {
        let (bank, voices) = try SoundBankSource.open(MIDIInstrument.soundBank)
        XCTAssertTrue(bank.valid)
        XCTAssertEqual(try bank.patches(), voices)
        XCTAssertEqual(Set(voices.map(\.id)).count, voices.count)
        let voice = try XCTUnwrap(voices.first { $0.program == 0 && !$0.drums && $0.bank == 0 })
        let builtIn = try XCTUnwrap(MIDIInstrument.lookup(0, drums: false, bank: 0))
        XCTAssertNotEqual(voice.id, builtIn.id)
        XCTAssertEqual(builtIn.id, "0")
        var song = MIDIComposition(bars: 1, notes: [MIDINote(pitch: 60, startTick: 0)])
        voice.apply(to: &song.current)
        XCTAssertEqual(song.current.voice, voice)
        let reopened = try MIDIProject.read(MIDIProject(song).data()).composition
        XCTAssertEqual(reopened.current.voice, voice)
        let excerpt = try XCTUnwrap(reopened.excerpt(in: 0..<480))
        XCTAssertEqual(excerpt.current.voice, voice)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: output) }
        try MIDITransport.renderWAV(excerpt, to: output)
        let file = try AVAudioFile(forReading: output)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        XCTAssertTrue((0..<Int(buffer.frameLength)).contains { abs(samples[$0]) > 0.001 })
        builtIn.apply(to: &song.current)
        XCTAssertNil(song.current.customPatch)
        XCTAssertEqual(song.current.voice, builtIn)
    }

    func testMissingBankIsNotSilentlySubstitutedAndInvalidFilesAreRejected() throws {
        let testFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sf2")
        defer { try? FileManager.default.removeItem(at: testFile) }
        try Data("not a bank".utf8).write(to: testFile)
        XCTAssertThrowsError(try SoundBankSource.open(testFile))
        let source = SoundBankSource(id: UUID(), name: testFile.lastPathComponent,
                                     bookmark: try testFile.bookmarkData(options: .minimalBookmark), scoped: false)
        try FileManager.default.removeItem(at: testFile)
        let patch = SoundBankPatch(source: source, msb: 121, name: "Test")
        XCTAssertThrowsError(try patch.load(MIDITrack(), into: AVAudioUnitSampler())) { error in
            XCTAssertTrue(error.localizedDescription.contains(testFile.lastPathComponent))
        }
        XCTAssertFalse(SoundBankPatch(source: source, msb: 128, name: "Invalid").valid)
        XCTAssertFalse(SoundBankPatch(source: source, msb: 121, name: "").valid)
    }
}
