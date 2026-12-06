import AVFoundation
import XCTest
@testable import Resona

final class FactoryMasteringTests: XCTestCase {
    func testAuditionPresetsRenderWithOriginalLengthAndSafePeak() async throws {
        let original = try fixture()
        let audition = try await prepare(original)
        defer { withExtendedLifetime(audition) {} }
        let previews = audition.previews
        XCTAssertEqual(FactoryPreset.masteringPresets.count, 10)
        XCTAssertEqual(previews.count, 11)

        for preset in FactoryPreset.allCases {
            let preview = try XCTUnwrap(previews[preset])
            let output = try WavInfo(url: preview.url)
            XCTAssertEqual(output.sampleCount, 240_000, preset.title)
            XCTAssertEqual(output.sampleRate, 48_000, preset.title)
            XCTAssertEqual(output.channelCount, 2, preset.title)
            XCTAssertEqual(output.bitsPerSample, 24, preset.title)
            XCTAssertTrue(preview.loudness.isFinite, preset.title)
            XCTAssertLessThanOrEqual(preview.truePeak, -1, preset.title)
        }

        let switchTest = try read(XCTUnwrap(previews[.switchTest]).url)
        let pulseOn = try level(switchTest, in: 99_000..<106_000)
        let pulseOff = try level(switchTest, in: 112_000..<119_000)
        XCTAssertGreaterThan(pulseOn - pulseOff, 15)
    }

    func testPresetsChangeToneDynamicsAndStereoAfterLevelMatching() async throws {
        let original = try fixture()
        let audition = try await prepare(original)
        defer { withExtendedLifetime(audition) {} }
        let renders = try FactoryPreset.masteringPresets.map { preset in
            (preset, try read(XCTUnwrap(audition.previews[preset]).url))
        }
        let audio = Dictionary(uniqueKeysWithValues: renders)
        let preserve = try XCTUnwrap(audio[.preserve])
        let quiet = try XCTUnwrap(audio[.quietLift])
        let open = try XCTUnwrap(audio[.open])
        let snap = try XCTUnwrap(audio[.snap])
        let dense = try XCTUnwrap(audio[.dense])
        let wide = try XCTUnwrap(audio[.wide])
        let center = try XCTUnwrap(audio[.center])

        XCTAssertGreaterThan(try quietContrast(quiet) - quietContrast(preserve), 1.0)
        XCTAssertGreaterThan(try highDetail(open) - highDetail(preserve), 5.0)
        XCTAssertGreaterThan(try attackContrast(snap) - attackContrast(dense), 1.0)
        XCTAssertGreaterThan(try stereoWidth(wide) - stereoWidth(center), 4.0)

        for (index, (preset, samples)) in renders.enumerated() {
            for (other, reference) in renders.dropFirst(index + 1) {
                XCTAssertGreaterThan(try gainMatchedResidual(samples, reference), 0.02,
                                     "\(preset.title) and \(other.title) differ too little after gain matching")
            }
        }
    }

    private func gainMatchedResidual(_ audio: AVAudioPCMBuffer, _ reference: AVAudioPCMBuffer) throws -> Double {
        let samples = try XCTUnwrap(audio.floatChannelData)
        let target = try XCTUnwrap(reference.floatChannelData)
        var inputPower = 0.0
        var targetPower = 0.0
        var cross = 0.0
        for frame in stride(from: 0, to: Int(audio.frameLength), by: 8) {
            for channel in 0..<2 {
                let input = Double(samples[channel][frame])
                let output = Double(target[channel][frame])
                inputPower += input * input
                targetPower += output * output
                cross += input * output
            }
        }
        return sqrt(max(0, 1 - cross * cross / (inputPower * targetPower)))
    }

    private func prepare(_ source: URL) async throws -> FactoryAudition {
        try await FactoryAudition.prepare(source: source, estimatedPCMBytes: 240_000 * 2 * 4) { _ in }
    }

    private func read(_ url: URL) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                   frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return buffer
    }

    private func quietContrast(_ audio: AVAudioPCMBuffer) throws -> Double {
        try level(audio, in: 16_000..<35_000) - level(audio, in: 65_000..<90_000)
    }

    private func attackContrast(_ audio: AVAudioPCMBuffer) throws -> Double {
        try level(audio, in: 96_048..<96_624) - level(audio, in: 110_400..<113_600)
    }

    private func level(_ audio: AVAudioPCMBuffer, in range: Range<Int>) throws -> Double {
        let samples = try XCTUnwrap(audio.floatChannelData)
        let total = range.reduce(0.0) { power, frame in
            let left = Double(samples[0][frame]), right = Double(samples[1][frame])
            return power + left * left + right * right
        }
        return 10 * log10(total / Double(range.count))
    }

    private func stereoWidth(_ audio: AVAudioPCMBuffer) throws -> Double {
        let samples = try XCTUnwrap(audio.floatChannelData)
        var side = 0.0
        var mid = 0.0
        for frame in 0..<Int(audio.frameLength) {
            let left = Double(samples[0][frame]), right = Double(samples[1][frame])
            side += (left - right) * (left - right)
            mid += (left + right) * (left + right)
        }
        return 10 * log10(side / mid)
    }

    private func highDetail(_ audio: AVAudioPCMBuffer) throws -> Double {
        let samples = try XCTUnwrap(audio.floatChannelData)
        let frames = 65_000..<89_000
        var power = 0.0
        var real = 0.0
        var imaginary = 0.0
        for frame in frames {
            let sample = Double(samples[0][frame] + samples[1][frame])
            let phase = 2 * Double.pi * Double(frame % 5) / 5
            real += sample * cos(phase)
            imaginary += sample * sin(phase)
            power += sample * sample
        }
        return 10 * log10((real * real + imaginary * imaginary) / (Double(frames.count) * power))
    }

    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let frames: AVAudioFrameCount = 240_000
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData)
        for frame in 0..<Int(frames) {
            let t = Double(frame) / 48_000
            let envelope = (t < 1 || (3.7..<4.6).contains(t)) ? 0.18 : 0.70
            let hitTime = t - 2
            let hit = (0..<0.08).contains(hitTime) ? 0.50 * exp(-hitTime / 0.011) * sin(2 * .pi * 1_400 * hitTime) : 0
            let mid = 0.23 * sin(2 * .pi * (84 * t + 1.3 * t * t))
                      + 0.20 * sin(2 * .pi * (610 * t + 11 * t * t))
                      + 0.015 * sin(2 * .pi * 9_600 * t)
                      + hit
            let side = 0.10 * sin(2 * .pi * (2_150 * t + 13 * t * t))
            samples[0][frame] = Float(envelope * (mid + side))
            samples[1][frame] = Float(envelope * (mid - side))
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
