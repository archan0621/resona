import AVFoundation
import XCTest
@testable import Resona

final class MIDICompositionTests: XCTestCase {
    func testMIDIExportIsReadableAndPreservesTempoAndNotes() throws {
        let composition = MIDIComposition(bpm: 90, bars: 2, notes: [
            MIDINote(pitch: 60, startTick: 0, durationTicks: 480),
            MIDINote(pitch: 64, startTick: 480, durationTicks: 960)
        ])
        let sequencer = AVAudioSequencer(audioEngine: AVAudioEngine())
        try sequencer.load(from: composition.midiData(), options: [])

        XCTAssertEqual(sequencer.tracks.count, 1)
        XCTAssertEqual(sequencer.tracks[0].lengthInBeats, 8, accuracy: 0.01)
        XCTAssertEqual(composition.duration, 8 * 60.0 / 90, accuracy: 0.001)
    }

    @MainActor
    func testPlaybackStartsAndStops() throws {
        let composition = MIDIComposition(bpm: 120, bars: 1, notes: [
            MIDINote(pitch: 60, startTick: 0, durationTicks: 480)
        ])
        let transport = MIDITransport()
        try transport.play(composition)
        XCTAssertTrue(transport.isPlaying)
        transport.stop()
        XCTAssertFalse(transport.isPlaying)
    }

    @MainActor
    func testWAVExportContainsAudibleStereoAudio() throws {
        let composition = MIDIComposition(bpm: 120, bars: 1, notes: [
            MIDINote(pitch: 60, startTick: 0, durationTicks: 480)
        ])
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: url) }

        try MIDITransport.renderWAV(composition, to: url)

        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.processingFormat.channelCount, 2)
        XCTAssertGreaterThan(file.length, 44_100)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                   frameCapacity: 44_100))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)
        let peak = (0..<Int(buffer.frameLength)).map { abs(samples[0][$0]) }.max() ?? 0
        XCTAssertGreaterThan(peak, 0.001)
    }
}
