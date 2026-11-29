import AVFoundation
import XCTest
@testable import Resona

final class AuditionMixTests: XCTestCase {
    @MainActor
    func testSwitchesOnTheNextBlockAtTheCorrespondingSourceFrame() async throws {
        let original = try wav(sample: 0.125)
        let preset = try wav(sample: -0.375)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        var files: [AuditionTrack: URL] = [.original: original]
        for profile in FactoryPreset.allCases { files[.preset(profile)] = preset }
        let mix = try await AuditionMix(files: files)
        defer { mix.stop() }

        try mix.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        try mix.engine.start()
        let startFrame = 1_037
        mix.schedule(from: AVAudioFramePosition(startFrame))
        mix.play(at: nil)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))

        func checkBlock(firstFrame: Int, level: Float, base: Float) throws {
            XCTAssertEqual(try mix.engine.renderOffline(512, to: buffer), .success)
            let samples = try XCTUnwrap(buffer.floatChannelData)
            XCTAssertEqual(buffer.frameLength, 512)
            for index in 0..<Int(buffer.frameLength) {
                XCTAssertEqual(samples[0][index], level * sample(base, frame: firstFrame + index), accuracy: 0.000001)
            }
        }

        try checkBlock(firstFrame: startFrame, level: 1, base: 0.125)
        XCTAssertTrue(mix.select(.preset(.dense), level: 0.5))
        try checkBlock(firstFrame: startFrame + 512, level: 0.5, base: -0.375)
        XCTAssertTrue(mix.select(.original, level: 1))
        try checkBlock(firstFrame: startFrame + 1_024, level: 1, base: 0.125)
        XCTAssertEqual(mix.engine.manualRenderingSampleTime, 1_536)
    }

    private func sample(_ base: Float, frame: Int) -> Float {
        base + Float(frame) / 65_536
    }

    private func wav(sample base: Float) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let frames: AVAudioFrameCount = 24_000
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        let samples = try XCTUnwrap(buffer.floatChannelData)
        buffer.frameLength = frames
        for frame in 0..<Int(frames) {
            samples[0][frame] = sample(base, frame: frame)
            samples[1][frame] = sample(base, frame: frame)
        }

        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true
        ])
        try file.write(from: buffer)
        return url
    }
}
