import AVFoundation
import XCTest
@testable import Resona

final class MasteringTests: XCTestCase {
    @MainActor
    func testMasterHandoffFreezesOneProjectMixAndOnlySwitchesItsOwnWindow() throws {
        let window = MasterHandoff()
        let other = MasterHandoff()
        var song = MIDIComposition(bars: 4, notes: [.init(pitch: 60, startTick: 0)])
        let mix = MasterHandoff.Mix(projectID: UUID(), song: song, title: "Mix", range: 240..<960, tail: false)
        XCTAssertTrue(window.send(mix))
        song.current.notes.removeAll()
        XCTAssertEqual(window.tab, .autoMaster)
        XCTAssertEqual(other.tab, .midi)
        XCTAssertNil(other.take())
        XCTAssertFalse(window.send(mix))
        let received = try XCTUnwrap(window.take())
        XCTAssertEqual(received.id, mix.id)
        XCTAssertEqual(received.song.current.notes.first?.pitch, 60)
        XCTAssertEqual(received.range, 240..<960)
        XCTAssertFalse(received.tail)
        XCTAssertNil(window.take())
        XCTAssertFalse(window.send(mix))
        window.update(busy: false, blind: false, pending: false)
        XCTAssertTrue(window.send(mix))
    }

    @MainActor
    func testMasterHandoffProtectsBlindComparisonsAndUnappliedChanges() {
        let window = MasterHandoff()
        let mix = MasterHandoff.Mix(projectID: UUID(), song: MIDIComposition(), title: "Mix", range: nil, tail: true)
        window.update(busy: false, blind: true, pending: false)
        XCTAssertFalse(window.send(mix))
        window.update(busy: false, blind: false, pending: true)
        XCTAssertFalse(window.send(mix))
        XCTAssertEqual(window.tab, .midi)
        XCTAssertNil(window.take())
        XCTAssertNotNil(window.warning)
        window.update(busy: false, blind: false, pending: false)
        XCTAssertNil(window.warning)
        XCTAssertTrue(window.send(mix))
    }

    func testSavedPresetRendersStereoWavWithPeakCeiling() throws {
        let source = try fixture()
        let output = temporaryWav()
        var preset = MasteringPreset()
        preset.name = "Ceiling test"
        preset.outputGain = 12
        preset.ceiling = -3

        let saved = try JSONEncoder().encode(preset)
        let restored = try JSONDecoder().decode(MasteringPreset.self, from: saved)
        XCTAssertEqual(restored.name, preset.name)
        XCTAssertEqual(restored.outputGain, preset.outputGain)

        try restored.render(source: source, output: output)

        let exported = try WavInfo(url: output)
        XCTAssertEqual(exported.sampleRate, 48_000)
        XCTAssertEqual(exported.channelCount, 2)
        XCTAssertEqual(exported.bitsPerSample, 24)
        XCTAssertEqual(exported.sampleCount, 4_800)

        let file = try AVAudioFile(forReading: output)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_800))
        try file.read(into: buffer)
        let samples = try XCTUnwrap(buffer.floatChannelData)
        let peak = (0..<Int(buffer.frameLength)).map { abs(samples[0][$0]) }.max()
        XCTAssertEqual(try XCTUnwrap(peak), powf(10, -3.0 / 20), accuracy: 0.000_1)
        for frame in 0..<Int(buffer.frameLength) {
            XCTAssertEqual(samples[1][frame], -0.5 * samples[0][frame], accuracy: 0.000_01)
        }
    }

    func testRenderingRefusesToOverwriteTheSource() throws {
        let source = try fixture()
        let original = try Data(contentsOf: source)
        XCTAssertThrowsError(try MasteringPreset().render(source: source, output: source))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    private func temporaryWav() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func fixture() throws -> URL {
        let url = temporaryWav()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        let samples = try XCTUnwrap(buffer.floatChannelData)
        buffer.frameLength = 4_800
        for frame in 0..<4_800 {
            let signal = Float(0.8 * sin(2 * .pi * Double(frame) / 48))
            samples[0][frame] = signal
            samples[1][frame] = -0.5 * signal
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

extension MasteringTests {
    func testHotFloatOriginalSetsCommonSafeLevelForMatchedAndBlindAuditions() {
        let levels: [FactoryPreset: Double] = [.balance: -13, .warm: -11, .switchTest: -42]
        for reverse in [false, true] {
            var mix = MasterComparison()
            mix.choose(.warm)
            for blind in [false, true] {
                if blind {
                    mix.matchLoudness = false
                    mix.startBlind(reverse: reverse)
                }
                for useB in [false, true] {
                    mix.listenToB(useB)
                    let dry = mix.listening == .original
                    let gain = Double(mix.level(original: -17, loudness: levels, sourceTruePeak: 3))
                    let trim = 20 * log10(gain)
                    XCTAssertEqual((dry ? -17 : -11) + trim, -21, accuracy: 0.0001)
                    if dry { XCTAssertEqual(3 + trim, -1, accuracy: 0.0001) }
                }
            }
        }
    }

    func testUnmatchedPeakProtectionOnlyAffectsOverloadedOriginal() {
        var mix = MasterComparison()
        mix.matchLoudness = false
        for peak in [-2.0, -0.1, 0, .nan] {
            XCTAssertEqual(mix.level(original: -14, loudness: [:], sourceTruePeak: peak), 1)
        }
        let dry = Double(mix.level(original: -14, loudness: [:], sourceTruePeak: 4))
        XCTAssertEqual(20 * log10(dry), -5, accuracy: 0.0001)
        for preset in FactoryPreset.allCases {
            mix.choose(preset)
            XCTAssertEqual(mix.level(original: -14, loudness: [preset: -12], sourceTruePeak: 4), 1)
        }
        mix.matchLoudness = true
        mix.original()
        let quieter = Double(mix.level(original: -10, loudness: [.wide: -18], sourceTruePeak: 4))
        XCTAssertEqual(20 * log10(quieter), -8, accuracy: 0.0001)
    }

    func testBlindComparisonKeepsOutputUntilRevealAndMatchesBothOrders() {
        let levels: [FactoryPreset: Double] = [.warm: -10, .snap: -14, .balance: -16, .switchTest: -45]
        for reverse in [false, true] {
            var mix = MasterComparison()
            mix.matchLoudness = false
            mix.choose(.warm)
            mix.setReference(.preset(.snap))
            mix.startBlind(reverse: reverse)
            XCTAssertEqual(mix.listening, .preset(reverse ? .warm : .snap))
            mix.choose(.dense)
            mix.original()
            XCTAssertEqual(mix.master, .warm)
            for useB in [false, true] {
                mix.listenToB(useB)
                let warm = useB != reverse
                XCTAssertEqual(mix.listening, .preset(warm ? .warm : .snap))
                let gain = Double(mix.level(original: -12, loudness: levels))
                XCTAssertEqual(20 * log10(gain) + (warm ? -10 : -14), -16, accuracy: 0.0001)
            }
            mix.reveal()
            XCTAssertEqual(mix.master, reverse ? .snap : .warm)
            XCTAssertTrue(mix.revealed?.b == mix.listening)
            XCTAssertNil(mix.blind)
            XCTAssertEqual(mix.level(original: -12, loudness: levels), 1)
        }
    }

    func testOriginalAndDiagnosticAuditionNeverReplaceTheExportPreset() {
        var mix = MasterComparison()
        mix.choose(.open)
        mix.choose(.switchTest)
        XCTAssertEqual(mix.master, .open)
        mix.setReference(.preset(.switchTest))
        XCTAssertEqual(mix.reference, .original)
        mix.original()
        mix.startBlind(reverse: false)
        mix.reveal()
        XCTAssertEqual(mix.master, .open)
        XCTAssertEqual(mix.listening, .original)
        mix.dismissReveal()
        XCTAssertNil(mix.revealed)
        XCTAssertEqual(mix.listening, .original)
        mix.listenToB(true)
        XCTAssertEqual(mix.listening, .preset(.open))
        XCTAssertEqual(mix.level(original: -19, loudness: [.open: -11]), 0.398107, accuracy: 0.00001)
        mix.setReference(.preset(.dense))
        mix.choose(.dense)
        XCTAssertEqual(mix.reference, .preset(.open))
        XCTAssertNil(mix.revealed)
    }
}
