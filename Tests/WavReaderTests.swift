import AVFoundation
import XCTest
@testable import Resona

final class WavReaderTests: XCTestCase {
    func testReadsWavMetadata() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: url) }

        try writeTestWav(to: url)
        let info = try WavInfo(url: url)

        XCTAssertEqual(info.sampleRate, 48_000)
        XCTAssertEqual(info.channelCount, 2)
        XCTAssertEqual(info.bitsPerSample, 16)
        XCTAssertEqual(info.sampleCount, 480)
        XCTAssertEqual(info.duration, 0.01, accuracy: 0.000_001)
    }

    func testRejectsInvalidWav() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: url) }

        try Data("invalid WAV".utf8).write(to: url)
        XCTAssertThrowsError(try WavInfo(url: url))
    }

    private func writeTestWav(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        buffer.frameLength = 480
        let samples = try XCTUnwrap(buffer.floatChannelData)
        for channel in 0..<2 {
            for frame in 0..<480 {
                samples[channel][frame] = 0
            }
        }

        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16
        ])
        try file.write(from: buffer)
    }
}
