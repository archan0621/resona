import AVFoundation
import XCTest
@testable import Resona

final class ComparisonTests: XCTestCase {
    func testGainAndLeadingSilenceDoNotAppearAsToneChange() throws {
        let original = try fixture { Self.mix(at: $0) }
        let mastered = try fixture(duration: 5 + 3767.0 / 48_000) { time in
            let sourceTime = time - 3767.0 / 48_000
            return sourceTime < 0 ? (0, 0) : Self.mix(at: sourceTime, gain: 2)
        }

        let report = try ComparisonResult(original: original, mastered: mastered)
        let aligned = try XCTUnwrap(report.aligned)
        XCTAssertEqual(aligned.offsetSeconds, 3767.0 / 48_000, accuracy: 0.000_03)
        XCTAssertEqual(aligned.overlapSeconds, 5, accuracy: 0.000_05)
        XCTAssertGreaterThan(aligned.correlation, 0.99)
        XCTAssertEqual(report.mastered.integrated - report.original.integrated, 6.02, accuracy: 0.15)
        XCTAssertEqual(report.mastered.truePeak - report.original.truePeak, 6.02, accuracy: 0.03)
        XCTAssertEqual(aligned.rmsChange, 6.02, accuracy: 0.03)
        XCTAssertEqual(aligned.crestChange, 0, accuracy: 0.03)
        XCTAssertEqual(aligned.masteredWidth - aligned.originalWidth, 0, accuracy: 0.05)
        XCTAssertGreaterThan(aligned.levels.count, 5)
        let bands = aligned.bands.filter { $0.change.isFinite }
        XCTAssertGreaterThan(bands.count, 2)
        for band in bands {
            XCTAssertEqual(band.change, 0, accuracy: 0.12, band.label)
        }
    }

    func testResampledWavsWithTrimmedStartStillAlign() throws {
        let trim = 2933.0 / 48_000
        let original = try fixture { Self.mix(at: $0) }
        let mastered = try fixture(rate: 44_100, duration: 5 - trim) { Self.mix(at: $0 + trim) }

        let report = try ComparisonResult(original: original, mastered: mastered)
        let aligned = try XCTUnwrap(report.aligned)
        XCTAssertEqual(aligned.offsetSeconds, -trim, accuracy: 0.000_06)
        XCTAssertEqual(aligned.overlapSeconds, 5 - trim, accuracy: 0.000_06)
        XCTAssertGreaterThan(aligned.correlation, 0.99)
        XCTAssertEqual(aligned.rmsChange, 0, accuracy: 0.05)
    }

    func testComparisonPresetCanBeSavedLoadedAndRendered() throws {
        let original = try fixture { Self.mix(at: $0) }
        let reference = try fixture { Self.mix(at: $0, gain: 1.5) }
        let report = try ComparisonResult(original: original, mastered: reference)
        var preset = try XCTUnwrap(report.preset)
        preset.name = "From Compare"
        XCTAssertEqual(preset.outputGain, 20 * log10(1.5), accuracy: 0.1)
        XCTAssertEqual(preset.ratio, 1)

        let encoded = try MasteringPresetLibrary.save(preset, in: Data(), replaceExisting: false)
        let loaded = try XCTUnwrap(MasteringPresetLibrary.load(encoded).first)
        XCTAssertEqual(loaded.name, "From Compare")
        XCTAssertThrowsError(try MasteringPresetLibrary.save(preset, in: encoded, replaceExisting: false))

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: output) }
        try loaded.render(source: original, output: output)
        let rendered = try ComparisonResult(original: original, mastered: output)
        let applied = try XCTUnwrap(rendered.aligned)
        XCTAssertEqual(applied.rmsChange, 20 * log10(1.5), accuracy: 0.1)
    }

    func testLowEndBoostAndWiderStereoAreVisible() throws {
        let original = try fixture { Self.mix(at: $0) }
        let mastered = try fixture { Self.mix(at: $0, bass: 2, width: 2) }

        let report = try ComparisonResult(original: original, mastered: mastered)
        let aligned = try XCTUnwrap(report.aligned)
        let low = try XCTUnwrap(aligned.bands.first { $0.lowHz == 80 })
        let mid = try XCTUnwrap(aligned.bands.first { $0.lowHz == 630 })
        XCTAssertGreaterThan(low.change, 1.5)
        XCTAssertGreaterThan(low.change - mid.change, 4)
        XCTAssertGreaterThan(aligned.masteredWidth - aligned.originalWidth, 2)
        XCTAssertLessThan(aligned.masteredStereoCorrelation, aligned.originalStereoCorrelation)
    }

    func testMonoFallbackAlignsWhenStereoContentChanges() throws {
        try assertMonoAlignment(delay: 0.001)
    }

    func testMonoFallbackFindsDelayBeyondOneSecond() throws {
        try assertMonoAlignment(delay: 1.25)
    }

    private func assertMonoAlignment(delay: Double) throws {
        let original = try fixture { time in
            let (left, right) = Self.mix(at: time)
            let mid = (left + right) * 0.125
            let side = Float(0.6 * sin(2 * .pi * (520 * time + 25 * time * time)))
            return (mid + side, mid - side)
        }
        let mastered = try fixture(duration: 5 + delay) { time in
            guard time >= delay else { return (0, 0) }
            let (left, right) = Self.mix(at: time - delay)
            let mid = (left + right) * 0.25
            return (mid, mid)
        }

        let report = try ComparisonResult(original: original, mastered: mastered)
        let aligned = try XCTUnwrap(report.aligned)
        XCTAssertEqual(aligned.offsetSeconds, delay, accuracy: 0.000_15)
        XCTAssertGreaterThan(aligned.correlation, 0.9)
    }

    func testQuieterWindowsReceiveMoreGain() throws {
        let original = try fixture { Self.mix(at: $0) }
        let mastered = try fixture { time in
            Self.mix(at: time, gain: time < 2.5 ? 2 : 1)
        }

        let report = try ComparisonResult(original: original, mastered: mastered)
        let aligned = try XCTUnwrap(report.aligned)
        XCTAssertLessThan(aligned.loudVsQuietGain, -4)
        XCTAssertLessThan(aligned.crestChange, 0)
    }

    func testLearnedPresetKeepsGainForBriefQuietSections() throws {
        func quiet(_ time: Double) -> Bool {
            (0.95..<1.75).contains(time) || (4.0..<4.8).contains(time)
        }
        func render(_ time: Double, reference: Bool) -> (Float, Float) {
            let envelope = time < 2.5 ? 0.25 : 0.75
            let input = quiet(time) ? 0.12 : 0.6
            let gain = reference ? (quiet(time) ? 2.5 : 1.25) : 1
            return Self.mix(at: time, gain: input * gain / envelope)
        }

        let original = try fixture(duration: 8) { render($0, reference: false) }
        let reference = try fixture(duration: 8) { render($0, reference: true) }
        let report = try ComparisonResult(original: original, mastered: reference)
        var preset = try XCTUnwrap(report.preset)
        let points = try XCTUnwrap(preset.gainCurve)
        XCTAssertGreaterThan(try XCTUnwrap(points.first).gain - XCTUnwrap(points.last).gain, 3)
        let check = try XCTUnwrap(report.presetCheck)
        XCTAssertTrue(check.quietError.isFinite)
        XCTAssertTrue(check.shortPeakError.isFinite)
        XCTAssertFalse(check.bands.isEmpty)

        preset.name = "Brief quiet sections"
        let data = try MasteringPresetLibrary.save(preset, in: Data(), replaceExisting: false)
        let restored = try XCTUnwrap(MasteringPresetLibrary.load(data).first)
        XCTAssertEqual(restored.gainCurve?.first?.gain, points.first?.gain)
        XCTAssertEqual(restored.attackMs, preset.attackMs)
        XCTAssertEqual(restored.releaseMs, preset.releaseMs)
    }

    func testUnrelatedFilesOnlyShowFullFileReadings() throws {
        let original = try fixture { Self.mix(at: $0) }
        let mastered = try fixture { time in
            let signal = Float(0.12 * sin(2 * .pi * 1_167 * time))
            return (signal, signal)
        }

        let report = try ComparisonResult(original: original, mastered: mastered)
        XCTAssertNil(report.aligned)
        XCTAssertNil(report.preset)
        XCTAssertNotNil(report.alignmentIssue)
        XCTAssertTrue(report.original.integrated.isFinite)
        XCTAssertTrue(report.mastered.integrated.isFinite)
    }

    func testSilenceHasNoLoudnessOrAlignment() throws {
        let silence = try fixture { _ in (0, 0) }
        let original = try fixture { Self.mix(at: $0) }

        let report = try ComparisonResult(original: original, mastered: silence)
        XCTAssertNil(report.aligned)
        XCTAssertFalse(report.mastered.integrated.isFinite)
        XCTAssertFalse(report.mastered.truePeak.isFinite)
    }

    private static func mix(at time: Double, gain: Double = 1, bass: Double = 1, width: Double = 1) -> (Float, Float) {
        let envelope = time < 2.5 ? 0.25 : 0.75
        let carrier = 0.21 * sin(2 * .pi * (160 * time + 39 * time * time))
        let detail = 0.11 * sin(2 * .pi * (710 * time + 17 * time * time))
        let low = 0.10 * bass * sin(2 * .pi * (106 * time + 0.9 * time * time))
        let side = 0.05 * width * sin(2 * .pi * (385 * time + 15 * time * time))
        return (Float(gain * envelope * (carrier + detail + low + side)),
                Float(gain * envelope * (carrier + detail + low - side)))
    }

    private func fixture(rate: Double = 48_000, duration: Double = 5,
                         render: (Double) -> (Float, Float)) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let frames = AVAudioFrameCount((rate * duration).rounded())
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData)
        for frame in 0..<Int(frames) {
            (samples[0][frame], samples[1][frame]) = render(Double(frame) / rate)
        }

        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true
        ])
        try file.write(from: buffer)
        return url
    }
}

extension ComparisonTests {
    @MainActor
    func testWaveformKeepsBothChannelsAndFinalPartialBlock() async throws {
        let frames = 48001
        let source = try fixture(duration: Double(frames) / 48000) { time in
            let frame = Int((time * 48000).rounded())
            if frame == 32768 { return (0.625, -0.625) }
            if frame == frames - 1 { return (0, -0.875) }
            return (0, 0)
        }
        let data = try await MasterWaveformData.load(url: source)
        XCTAssertEqual(data.duration, Double(frames) / 48000, accuracy: 1e-9)
        XCTAssertEqual(data.focus, 0..<data.duration)
        XCTAssertEqual(data.peak, 0.875)
        XCTAssertEqual(data.peaks.filter { $0 > 0 }, [0.625, 0.875])
        XCTAssertEqual(data.peaks.last, 0.875)
        XCTAssertLessThanOrEqual(data.peaks.count, 8192)
    }

    @MainActor
    func testWaveformFocusPrefersSustainedMusicOverIsolatedLouderAttack() async throws {
        let source = try fixture(rate: 44100, duration: 34) { time in
            if time < 0.01 { return (1, 1) }
            if (15..<27).contains(time) {
                let value = Float(0.25 * sin(time * 440 * 2 * .pi))
                return (value, -value)
            }
            return (0.001, 0.001)
        }
        let data = try await MasterWaveformData.load(url: source)
        XCTAssertEqual(data.peak, 1)
        XCTAssertEqual(data.focus.lowerBound, 15, accuracy: 0.25)
        XCTAssertEqual(data.focus.upperBound, 27, accuracy: 0.25)
        XCTAssertLessThanOrEqual(data.peaks.count, 8192)
    }

    @MainActor
    func testWaveformSilenceAndSubQuarterSecondClipHaveValidFocus() async throws {
        let silence = try fixture(rate: 16000, duration: 19) { _ in (0, 0) }
        let quiet = try await MasterWaveformData.load(url: silence)
        XCTAssertEqual(quiet.peak, 0)
        XCTAssertTrue(quiet.peaks.allSatisfy { $0 == 0 })
        XCTAssertEqual(quiet.focus, 0..<12)
        let short = try fixture(rate: 48000, duration: 0.01) { _ in (-0.5, 0) }
        let clip = try await MasterWaveformData.load(url: short)
        XCTAssertEqual(clip.peak, 0.5)
        XCTAssertEqual(clip.peaks.count, 480)
        XCTAssertEqual(clip.focus, 0..<0.01)
    }

    func testWaveformLoopDragClampsToFileAndKeepsOppositeEdgeFixed() {
        func drag(_ a: Double, _ b: Double, loop: Range<Double>? = nil) -> Range<Double> {
            MasterWaveform.loopRange(start: a, end: b, width: 1000, duration: 10, current: loop)
        }
        XCTAssertEqual(drag(700, 200), 2..<7)
        XCTAssertEqual(drag(-10, 1200), 0..<10)
        XCTAssertEqual(drag(997, 1001), 9.75..<10)
        XCTAssertEqual(drag(700, 695), 6.75..<7)
        XCTAssertEqual(drag(199, 800, loop: 2..<7), 6.75..<7)
        XCTAssertEqual(drag(702, 100, loop: 2..<7), 2..<2.25)
        XCTAssertEqual(MasterWaveform.loopRange(start: 42, end: 45, width: 100, duration: 0.08, current: nil), 0..<0.08)
    }
}

extension ComparisonTests {
    @MainActor
    func testMasterSourceSurvivesSameLengthReplacementAndReleasesOnlyItsOwnCopy() async throws {
        let original = try fixture(duration: 3) { _ in (0.25, -0.5) }
        let replacement = try fixture(duration: 3) { _ in (-0.75, 0) }
        var first: MasterSource? = try await MasterSource.load(original)
        let copy = try XCTUnwrap(first?.snapshot)
        XCTAssertEqual(first?.url, original)
        XCTAssertNotEqual(copy, original)
        XCTAssertEqual(first?.info.sampleCount, 144_000)
        XCTAssertEqual(first?.waveform.peak, 0.5)
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: original))

        try Data(contentsOf: replacement).write(to: original, options: .atomic)
        let second = try await MasterSource.load(original)
        XCTAssertEqual(second.waveform.peak, 0.75)
        let dry = try await MasterWaveformData.load(url: copy)
        XCTAssertEqual(dry.peak, 0.5)
        first = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().path))
        XCTAssertEqual(try Data(contentsOf: second.snapshot), try Data(contentsOf: original))
    }

    @MainActor
    func testMasterSourceRejectsTooShortInputAndHonorsCancellation() async throws {
        let short = try fixture(duration: 0.49) { _ in (0, 0) }
        do {
            _ = try await MasterSource.load(short)
            XCTFail("A clip below the mastering minimum was accepted")
        } catch {
            XCTAssertTrue(FileManager.default.fileExists(atPath: short.path))
        }
        let valid = try fixture(duration: 0.5) { _ in (0.125, -0.125) }
        let load = Task { @MainActor in try await MasterSource.load(valid) }
        load.cancel()
        do {
            _ = try await load.value
            XCTFail("A cancelled import returned a source")
        } catch is CancellationError {}
        let source = try await MasterSource.load(valid)
        XCTAssertEqual(source.waveform.duration, 0.5)
    }
}
