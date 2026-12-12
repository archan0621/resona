import AVFoundation
import XCTest
@testable import Resona

final class FactoryMasteringTests: XCTestCase {
    func testSongAndSelectionFeedMasteringWithoutChangingTheMixOrSnapshot() async throws {
        let song = MIDIComposition(bpm: 120, bars: 1, notes: [
            MIDINote(pitch: 60, startTick: 0, durationTicks: 360),
            MIDINote(pitch: 64, startTick: 480, durationTicks: 720),
            MIDINote(pitch: 67, startTick: 960, durationTicks: 720)
        ])
        let original = song
        let cases: [(Range<Int>?, Bool, Int64)] = [(nil, true, 132_300), (480..<1440, false, 44_100)]
        for (range, tail, frames) in cases {
            let title = range == nil ? "../테스트: Mix\nA.WAV" : " .. / : "
            let source = try await MasterSource.bounce(song, title: title, range: range, tail: tail)
            defer { source.discardSnapshot() }
            XCTAssertEqual(source.url.lastPathComponent, range == nil ? "테스트 Mix A.wav" : "Mix.wav")
            XCTAssertEqual(source.snapshot.lastPathComponent, "Original.wav")
            XCTAssertFalse(FileManager.default.fileExists(atPath: source.url.path))
            XCTAssertEqual(source.info.sampleRate, 44_100)
            XCTAssertEqual(source.info.channelCount, 2)
            XCTAssertEqual(source.info.bitsPerSample, 32)
            XCTAssertEqual(source.info.sampleCount, frames)
            XCTAssertEqual(try AVAudioFile(forReading: source.snapshot).fileFormat.commonFormat, .pcmFormatFloat32)
            XCTAssertEqual(source.waveform.duration, Double(frames) / 44_100, accuracy: 0.00001)
            XCTAssertGreaterThan(source.waveform.peak, 0.001)
            let dry = try Data(contentsOf: source.snapshot)
            let audition = try await FactoryAudition.prepare(source: source.snapshot, estimatedPCMBytes: frames * 8) { _ in }
            defer { audition.discardPreviews() }
            XCTAssertTrue(audition.sourceLoudness.isFinite)
            XCTAssertEqual(audition.previews.count, FactoryPreset.allCases.count)
            for preview in audition.previews.values {
                let info = try WavInfo(url: preview.url)
                XCTAssertEqual(info.sampleCount, frames)
                XCTAssertEqual(info.bitsPerSample, 24)
                XCTAssertEqual(info.sampleRate, 44_100)
                XCTAssertTrue(preview.loudness.isFinite)
                XCTAssertLessThanOrEqual(preview.truePeak, -1)
            }
            XCTAssertEqual(try Data(contentsOf: source.snapshot), dry)
            XCTAssertEqual(song, original)
        }
    }

    func testMixHandoffRejectsInvalidLengthAndSilence() async throws {
        let song = MIDIComposition(bpm: 120, bars: 1, notes: [MIDINote(pitch: 60, startTick: 960)])
        var long = song
        long.bars = 1024
        var muted = song
        muted.current.muted = true
        let cases: [(MIDIComposition, Range<Int>?, String)] = [
            (long, nil, "24 million"),
            (song, 480..<480, "nonempty range"),
            (song, 0..<(song.endTick + 1), "inside the project"),
            (song, 0..<479, "half a second"),
            (muted, nil, "audible signal"),
            (song, 0..<480, "audible signal")
        ]
        for (mix, range, reason) in cases {
            do {
                _ = try await MasterSource.bounce(mix, title: "", range: range, tail: false)
                XCTFail("Accepted an invalid mastering source")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(reason), error.localizedDescription)
            }
        }
    }

    @MainActor
    func testCancelledMixHandoffDoesNotPublishASnapshot() async throws {
        let song = MIDIComposition(notes: [MIDINote(pitch: 60, startTick: 0)])
        let job = Task { @MainActor in
            try await MasterSource.bounce(song, title: "Cancelled", range: nil, tail: true)
        }
        job.cancel()
        do {
            _ = try await job.value
            XCTFail("Published a cancelled mix")
        } catch is CancellationError {}
    }

    func testStorageBudgetIncludesAll24BitPreviewsAndHandlesUnknownCapacity() {
        let storage = FactoryPreviewStorage(estimatedPCMBytes: 24_000_000 * 2 * 4)
        XCTAssertEqual(storage.requiredBytes, 1_588_239_360)
        XCTAssertNoThrow(try storage.check(availableBytes: nil))
        XCTAssertNoThrow(try storage.check(availableBytes: -1))
        XCTAssertNoThrow(try storage.check(availableBytes: storage.requiredBytes))
        XCTAssertThrowsError(try storage.check(availableBytes: storage.requiredBytes - 1))
        XCTAssertThrowsError(try storage.check(availableBytes: 800_000_000)) { error in
            XCTAssertTrue(error.localizedDescription.contains("1589 MB"))
            XCTAssertTrue(error.localizedDescription.contains("800 MB"))
        }
    }

    func testStorageBudgetRoundsPartialSamplesAndSaturatesAtIntegerLimit() {
        let empty = FactoryPreviewStorage(estimatedPCMBytes: 0).requiredBytes
        XCTAssertEqual(FactoryPreviewStorage(estimatedPCMBytes: .min).requiredBytes, empty)
        XCTAssertEqual(FactoryPreviewStorage(estimatedPCMBytes: 5).requiredBytes, empty + 2 * 3 * 11)
        let huge = FactoryPreviewStorage(estimatedPCMBytes: .max)
        XCTAssertEqual(huge.requiredBytes, Int64.max)
        XCTAssertThrowsError(try huge.check(availableBytes: 0))
        XCTAssertNoThrow(try huge.check(availableBytes: nil))
    }

    func testReplacingPreviewBankRemovesOnlyRetiredFilesWithViewReferencesAlive() async throws {
        let source = try await MasterSource.load(fixture())
        let old = try await prepare(source.snapshot)
        let oldURL = try XCTUnwrap(old.previews[.balance]?.url)
        let new = try await prepare(source.snapshot)
        let newURL = try XCTUnwrap(new.previews[.balance]?.url)
        defer { withExtendedLifetime(new) {} }
        old.discardPreviews()
        old.discardPreviews()
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
        XCTAssertEqual(try WavInfo(url: newURL).sampleCount, source.info.sampleCount)
        XCTAssertEqual(try WavInfo(url: source.snapshot).sampleCount, source.info.sampleCount)
        source.discardSnapshot()
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.snapshot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.url.path))
    }

    func testAuditionPresetsRenderWithOriginalLengthAndSafePeak() async throws {
        let original = try fixture()
        let audition = try await prepare(original)
        defer { withExtendedLifetime(audition) {} }
        let previews = audition.previews
        XCTAssertEqual(audition.settings, FactorySettings())
        XCTAssertEqual(previews[.balance]?.targetLUFS, -12.8)
        XCTAssertEqual(previews[.preserve]?.targetLUFS, -14)
        XCTAssertEqual(previews[.dense]?.targetLUFS, -9.5)
        XCTAssertFalse(audition.recommendationReason.isEmpty)
        let meter = try ComparisonResult(original: original, mastered: XCTUnwrap(previews[.balance]).url)
        XCTAssertEqual(audition.sourceLoudness, meter.original.integrated, accuracy: 0.01)
        XCTAssertEqual(audition.sourceTruePeak, meter.original.truePeak, accuracy: 0.01)
        XCTAssertEqual(audition.sourceRange, meter.original.range, accuracy: 0.01)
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

    func testIntensityChangesToneWidthAndDynamicsWithTheSameTarget() async throws {
        let original = try fixture()
        let low = try await prepare(original, settings: .init(intensity: 0.5, targetLUFS: -18))
        let high = try await prepare(original, settings: .init(intensity: 1.5, targetLUFS: -18))
        defer { withExtendedLifetime((low, high)) {} }
        let gentle = try read(XCTUnwrap(low.previews[.open]).url)
        let strong = try read(XCTUnwrap(high.previews[.open]).url)
        XCTAssertGreaterThan(try highDetail(strong) - highDetail(gentle), 3)
        XCTAssertGreaterThan(try gainMatchedResidual(gentle, strong), 0.05)
        let narrow = try read(XCTUnwrap(low.previews[.wide]).url)
        let wide = try read(XCTUnwrap(high.previews[.wide]).url)
        XCTAssertGreaterThan(try stereoWidth(wide) - stereoWidth(narrow), 1)
        let mild = try read(XCTUnwrap(low.previews[.quietLift]).url)
        let lifted = try read(XCTUnwrap(high.previews[.quietLift]).url)
        XCTAssertGreaterThan(try quietContrast(lifted) - quietContrast(mild), 0.5)
        for result in [low, high] {
            XCTAssertEqual(result.previews.count, FactoryPreset.allCases.count)
            XCTAssertTrue(result.previews.values.allSatisfy { $0.targetLUFS == -18 && $0.truePeak <= -1 })
        }
    }

    func testMonoToneReachesConfiguredLoudnessAndPreservesTiming() async throws {
        let source = try monoFixture { 0.8 * sin(2 * .pi * 1000 * $0) }
        let settings = FactorySettings(intensity: 1.25, targetLUFS: -16, ceiling: -3)
        let audition = try await prepare(source, settings: settings)
        defer { withExtendedLifetime(audition) {} }
        XCTAssertEqual(audition.settings, settings)
        XCTAssertEqual(audition.recommended, .preserve)
        for preset in FactoryPreset.masteringPresets {
            let preview = try XCTUnwrap(audition.previews[preset])
            XCTAssertEqual(preview.loudness, -16, accuracy: 0.1, preset.title)
            XCTAssertEqual(preview.sideScale, 1, preset.title)
            XCTAssertLessThanOrEqual(preview.truePeak, -3, preset.title)
            let output = try WavInfo(url: preview.url)
            XCTAssertEqual(output.channelCount, 1)
            XCTAssertEqual(output.sampleCount, 96_000)
        }
    }

    func testDenseTargetCannotForceExcessiveLimitingOnSparsePeaks() async throws {
        let source = try monoFixture { time in
            let level = (1..<1.004).contains(time) ? 0.95 : 0.04
            return level * sin(2 * .pi * 1000 * time)
        }
        let settings = FactorySettings(intensity: 1.5, targetLUFS: -8, ceiling: -3)
        let audition = try await prepare(source, settings: settings)
        defer { withExtendedLifetime(audition) {} }
        for preview in audition.previews.values {
            XCTAssertLessThanOrEqual(preview.truePeak, -3)
            XCTAssertLessThanOrEqual(preview.peakReduction, 3.001)
        }
        let master = try XCTUnwrap(audition.previews[.dense])
        XCTAssertGreaterThan(master.peakReduction, 0)
        XCTAssertLessThan(master.loudness, -9)
        let measured = try ComparisonResult(original: source, mastered: master.url).mastered
        XCTAssertEqual(master.loudness, measured.integrated, accuracy: 0.02)
        XCTAssertEqual(master.truePeak, measured.truePeak, accuracy: 0.02)
        XCTAssertLessThanOrEqual(measured.truePeak, -3)
    }

    func testEQCurveIsFlatByDefaultAndBoundsTheNativeRequest() {
        let defaults = FactorySettings()
        XCTAssertEqual(defaults.width, 1)
        let flat = defaults.eqCurve(rate: 44_100)
        XCTAssertEqual(flat.count, 128)
        XCTAssertTrue(flat.allSatisfy { abs($0) < 0.001 })
        let eq = FactorySettings(bassDB: 6, midDB: -6, trebleDB: 6)
        XCTAssertNil(eq.validationError)
        XCTAssertEqual(eq.eqCurve(rate: 192_000, count: 1024).count, 1024)
        let endpoints = eq.eqCurve(rate: 8_000, count: 2)
        XCTAssertEqual(endpoints.count, 2)
        XCTAssertTrue(endpoints.allSatisfy { $0.isFinite && $0 > 5 })
        for rate in [Int.min, 7_999, 192_001, Int.max] {
            XCTAssertTrue(eq.eqCurve(rate: rate).isEmpty)
        }
        for count in [Int.min, 1, 1025, Int.max] {
            XCTAssertTrue(eq.eqCurve(rate: 48_000, count: count).isEmpty)
        }
    }

    func testBandLimitsAndBellFrequencyTrackTheLogarithmicDisplay() throws {
        XCTAssertNil(FactorySettings(bassHz: 40, midHz: 350, trebleHz: 3200).validationError)
        XCTAssertNil(FactorySettings(bassHz: 300, midHz: 3000, trebleHz: 16000).validationError)
        for center in [350.0, 1000, 3000] {
            let curve = FactorySettings(midDB: 6, midHz: center).eqCurve(rate: 48_000, count: 1024)
            let index = try XCTUnwrap(curve.indices.max { curve[$0] < curve[$1] })
            let peak = 20 * pow(1000, Double(index) / Double(curve.count - 1))
            XCTAssertEqual(peak, center, accuracy: center * 0.004)
            XCTAssertEqual(curve[index], 6, accuracy: 0.01)
        }
        let high = FactorySettings(trebleDB: -5, trebleHz: 16000)
        let low = FactorySettings(trebleDB: -5, trebleHz: 3200)
        XCTAssertEqual(high.eqCurve(rate: 8000), low.eqCurve(rate: 8000))
        XCTAssertNotEqual(high.eqCurve(rate: 48_000), low.eqCurve(rate: 48_000))
    }

    func testBypassRetainsUserTrimsAndWidthButRendersNeutralEQ() async throws {
        let source = try fixture()
        let neutral = FactorySettings(width: 0.6)
        var settings = FactorySettings(bassDB: -5, midDB: 4, trebleDB: 6, width: 0.6,
                                       bassHz: 200, midHz: 1900, trebleHz: 6000)
        let enabled = settings.eqCurve(rate: 48_000)
        settings.eqEnabled = false
        XCTAssertEqual(settings.eqCurve(rate: 48_000), neutral.eqCurve(rate: 48_000))
        let baseline = try await prepare(source, settings: neutral)
        let bypassed = try await prepare(source, settings: settings)
        defer {
            baseline.discardPreviews()
            bypassed.discardPreviews()
        }
        XCTAssertEqual(bypassed.settings, settings)
        let a = try XCTUnwrap(baseline.previews[.preserve])
        let b = try XCTUnwrap(bypassed.previews[.preserve])
        XCTAssertEqual(b.sideScale, 0.6, accuracy: 0.0001)
        XCTAssertLessThan(try gainMatchedResidual(read(a.url), read(b.url)), 0.0001)
        settings.eqEnabled = true
        XCTAssertEqual(settings.eqCurve(rate: 48_000), enabled)
        XCTAssertNotEqual(enabled, neutral.eqCurve(rate: 48_000))
    }

    func testRenderedEQMatchesTheCurveAtEqualLoudnessIncludingLowSampleRates() async throws {
        for rate in [48_000, 8_000] {
            let frequencies: [Double] = [30, 1000, rate == 8000 ? 3600 : 16_000]
            let source = try monoFixture(rate: rate) { time in
                frequencies.reduce(0.0) { $0 + 0.1 * sin(2 * .pi * $1 * time) }
            }
            let neutral = FactorySettings(targetLUFS: -18, ceiling: -3)
            let baseline = try await prepare(source, settings: neutral)
            defer { baseline.discardPreviews() }
            let dry = try read(XCTUnwrap(baseline.previews[.preserve]).url)
            XCTAssertEqual(try XCTUnwrap(baseline.previews[.preserve]).loudness, -18, accuracy: 0.1)
            let reference = try frequencies.map { try toneDB(dry, hz: $0) }
            let trims: [(Double, Double, Double)] = rate == 8000
                ? [(3, -4, 6)] : [(6, 0, 0), (0, -6, 0), (0, 0, 6)]
            for (bass, mid, treble) in trims {
                let settings = FactorySettings(targetLUFS: -18, ceiling: -3, bassDB: bass,
                                               midDB: mid, trebleDB: treble, width: 2)
                let result = try await prepare(source, settings: settings)
                defer { result.discardPreviews() }
                let master = try XCTUnwrap(result.previews[.preserve])
                XCTAssertEqual(master.sideScale, 1)
                XCTAssertEqual(master.loudness, -18, accuracy: 0.1)
                XCTAssertTrue(result.previews.values.allSatisfy { $0.truePeak <= -3 })
                let audio = try read(master.url)
                XCTAssertEqual(audio.format.channelCount, 1)
                XCTAssertEqual(audio.format.sampleRate, Double(rate))
                let curve = settings.eqCurve(rate: rate, count: 1024)
                guard curve.count == 1024 else { return XCTFail("Missing EQ curve") }
                let span = log(min(20_000, Double(rate) * 0.49) / 20)
                let expected = frequencies.map { hz in
                    curve[Int((log(hz / 20) / span * Double(curve.count - 1)).rounded())]
                }
                let change = try frequencies.indices.map { i in
                    try toneDB(audio, hz: frequencies[i]) - reference[i]
                }
                // Subtract the 1 kHz gain to cancel the final normalization.
                for i in [0, 2] {
                    XCTAssertEqual(change[i] - change[1], expected[i] - expected[1], accuracy: 0.25)
                }
                XCTAssertGreaterThan(max(change[0], change[2]) - change[1], 4.5)
            }
        }
    }

    func testWidthFoldsToMonoOrDoublesTheSideSignalAtEqualLoudness() async throws {
        let source = try fixture()
        var widths = [Double]()
        for width in [0.0, 1, 2] {
            let settings = FactorySettings(targetLUFS: -18, ceiling: -2, width: width)
            let result = try await prepare(source, settings: settings)
            defer { result.discardPreviews() }
            let preview = try XCTUnwrap(result.previews[.preserve])
            XCTAssertEqual(preview.sideScale, width, accuracy: 0.0001)
            XCTAssertEqual(preview.loudness, -18, accuracy: 0.1)
            XCTAssertTrue(result.previews.values.allSatisfy { $0.truePeak <= -2 })
            let audio = try read(preview.url)
            XCTAssertEqual(audio.format.channelCount, 2)
            let measured = try stereoWidth(audio)
            if width == 0 {
                XCTAssertLessThan(measured, -95)
            } else {
                widths.append(measured)
            }
        }
        XCTAssertEqual(widths[1] - widths[0], 20 * log10(2.0), accuracy: 0.05)
    }

    func testInvalidSettingsAndSilentAudioAreRejected() async throws {
        let source = try monoFixture { _ in 0 }
        let invalid: [FactorySettings] = [
            .init(intensity: 0.49), .init(intensity: 1.51), .init(intensity: .nan),
            .init(targetLUFS: -18.01), .init(targetLUFS: -7.99), .init(targetLUFS: .infinity),
            .init(ceiling: -3.01), .init(ceiling: -0.99), .init(ceiling: .nan),
            .init(bassDB: -6.01), .init(bassDB: .nan), .init(midDB: 6.01), .init(midDB: -.infinity),
            .init(trebleDB: -6.01), .init(trebleDB: .infinity),
            .init(width: -0.01), .init(width: 2.01), .init(width: .nan),
            .init(bassHz: 39), .init(bassHz: 301), .init(bassHz: .nan),
            .init(midHz: 349), .init(midHz: 3001), .init(midHz: .infinity),
            .init(trebleHz: 3199), .init(trebleHz: 16001), .init(trebleHz: .nan),
            .init(midDB: .nan, eqEnabled: false), .init(bassDB: 7, eqEnabled: false)
        ]
        for settings in invalid {
            let reason = try XCTUnwrap(settings.validationError)
            XCTAssertTrue(settings.eqCurve(rate: 48_000).isEmpty)
            do {
                _ = try await prepare(source, settings: settings)
                XCTFail("Invalid controls reached rendering")
            } catch {
                XCTAssertEqual(error.localizedDescription, reason)
            }
        }
        do {
            _ = try await prepare(source)
            XCTFail("Silence should not produce a master")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("audible signal"))
        }
    }

    func testCancellingAfterFirstPreviewDrainsWorkersWithoutPublishingSet() async throws {
        let source = try fixture()
        let job = Task {
            try await FactoryAudition.prepare(source: source, estimatedPCMBytes: 240_000 * 2 * 4) { count in
                XCTAssertEqual(count, 1)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await job.value
            XCTFail("Cancelled audition should not publish previews")
        } catch is CancellationError {}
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

    private func prepare(_ source: URL, settings: FactorySettings = .init()) async throws -> FactoryAudition {
        try await FactoryAudition.prepare(source: source, estimatedPCMBytes: 240_000 * 2 * 4, settings: settings) { _ in }
    }

    private func monoFixture(rate: Int = 48_000, _ sample: (Double) -> Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * 2)))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for frame in 0..<Int(buffer.frameLength) { samples[frame] = Float(sample(Double(frame) / Double(rate))) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }

    // Measure the final second of whole cycles after filter and attack transients settle.
    private func toneDB(_ audio: AVAudioPCMBuffer, hz: Double) throws -> Double {
        let samples = try XCTUnwrap(audio.floatChannelData)[0]
        let rate = audio.format.sampleRate
        var real = 0.0, imaginary = 0.0
        for frame in Int(rate)..<Int(audio.frameLength) {
            let phase = 2 * Double.pi * hz * Double(frame) / rate
            real += Double(samples[frame]) * cos(phase)
            imaginary += Double(samples[frame]) * sin(phase)
        }
        return 20 * log10(hypot(real, imaginary) * 2 / rate)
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
