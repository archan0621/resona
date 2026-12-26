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

    @MainActor
    func testAuditionLoopWrapsWithoutPollingAndSwitchesAtMatchedLevel() async throws {
        let rate = 44_100.0
        let original = try wav(sample: 0.125, rate: rate)
        // Twice the level with inverted polarity exposes even a one-sample crossfade.
        let mastered = try wav(sample: 0.125, rate: rate, gain: -2)
        var files: [AuditionTrack: URL] = [.original: original]
        for preset in FactoryPreset.allCases { files[.preset(preset)] = mastered }
        let mix = try await AuditionMix(files: files)
        let transport = AuditionTransport(mix: mix)
        defer { transport.reset() }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        try mix.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        let lower = 1037, upper = 12110
        let loop = Double(lower) / rate ..< Double(upper) / rate
        try transport.setLoop(loop)
        XCTAssertEqual(transport.loopRange, loop)
        XCTAssertEqual(transport.position, loop.lowerBound)
        XCTAssertEqual(transport.duration, 24000 / rate)
        try transport.seek(Double(upper - 53) / rate)
        try transport.toggle()

        var cursor = upper - 53
        func render(sign: Float) throws {
            XCTAssertEqual(try mix.engine.renderOffline(512, to: buffer), .success)
            let channels = try XCTUnwrap(buffer.floatChannelData)
            for i in 0..<512 {
                let target = sign * sample(0.125, frame: cursor)
                for ch in 0..<2 where abs(channels[ch][i] - target) > 0.000001 {
                    return XCTFail("Channel \(ch), source frame \(cursor): \(channels[ch][i]) vs \(target)")
                }
                cursor += 1
                if cursor == upper { cursor = lower }
            }
        }
        for preset in FactoryPreset.allCases {
            try render(sign: 1)
            transport.select(.preset(preset), level: 0.5)
            for _ in 0..<5 { try render(sign: -1) }
            transport.select(.original, level: 1)
        }
        // No transport updates occurred over three complete cycles.
        transport.update()
        XCTAssertTrue(transport.isPlaying)
        XCTAssertEqual(transport.position, Double(cursor) / rate, accuracy: 1e-10)
        transport.pause()
        try transport.toggle()
        try render(sign: 1)
        try transport.seek(Double(upper - 2) / rate)
        cursor = upper - 2
        try render(sign: 1)
        XCTAssertThrowsError(try transport.setLoop(0..<0.05))
        XCTAssertTrue(transport.isPlaying)
        XCTAssertEqual(transport.loopRange, loop)
        try transport.setLoop(nil)
        XCTAssertNil(transport.loopRange)
        XCTAssertEqual(transport.position, Double(cursor) / rate, accuracy: 1e-10)
        try render(sign: 1)
        try transport.setLoop(loop)
        try transport.seek(2_137 / rate)
        cursor = 2137
        try render(sign: 1)
        try transport.seek(17_200 / rate, clearingLoop: true)
        XCTAssertTrue(transport.isPlaying)
        XCTAssertNil(transport.loopRange)
        cursor = 17200
        try render(sign: 1)
        transport.reset()
        XCTAssertFalse(transport.isPlaying)
        XCTAssertEqual(transport.duration, 0)
        XCTAssertEqual(transport.position, 0)
    }

    @MainActor
    func testPreparingAuditionReturnsLastRenderedPositionWithoutUIUpdate() async throws {
        let source = try wav(sample: 0.125)
        let mix = try await AuditionMix(files: [.original: source])
        let transport = AuditionTransport(mix: mix)
        defer { transport.reset() }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try mix.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        let loop = 0.125..<0.375
        try transport.setLoop(loop)
        try transport.seek(17900.0 / 48000)
        try transport.toggle()
        XCTAssertEqual(try mix.engine.renderOffline(512, to: buffer), .success)
        let preview = FactoryPreview(url: source, loudness: -14, truePeak: -1, range: 4, peakReduction: 0,
                                     quietLift: 0, lowCut: 0, highCut: 0, sideScale: 1)
        let previews = Dictionary(uniqueKeysWithValues: FactoryPreset.allCases.map { ($0, preview) })
        let previous = try await transport.prepare(source: source, previews: previews)
        XCTAssertTrue(previous.playing)
        XCTAssertEqual(previous.loop, loop)
        XCTAssertEqual(previous.position, 6412.0 / 48000, accuracy: 1e-10)
        XCTAssertFalse(transport.isPlaying)
        XCTAssertNil(transport.loopRange)
        XCTAssertEqual(transport.position, 0)
    }

    @MainActor
    func testStreamingAuditionLoopKeepsMonoPlayersAlignedPastInitialQueue() async throws {
        let source = try wav(sample: -0.5, rate: 44100, channels: 1, frames: 72000)
        let master = try wav(sample: -0.5, rate: 44100, channels: 1, frames: 72000, gain: -2)
        let mix = try await AuditionMix(files: [.original: source, .preset(.dense): master])
        defer { mix.stop() }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        try mix.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        try mix.scheduleLoop(131..<68108, from: 68000)
        try mix.engine.start()
        mix.play(at: nil)
        var cursor = 68000
        // The main mixer's centered mono input applies equal-power pan gain.
        let centerGain = Float(0.5).squareRoot()
        for block in 0..<350 {
            let original = block.isMultiple(of: 2)
            mix.select(original ? .original : .preset(.dense), level: original ? 1 : 0.5)
            XCTAssertEqual(try mix.engine.renderOffline(1024, to: buffer), .success)
            let channel = try XCTUnwrap(buffer.floatChannelData)[0]
            for i in 0..<1024 {
                let target = sample(-0.5, frame: cursor) * (original ? centerGain : -centerGain)
                guard abs(channel[i] - target) < 0.000001 else {
                    return XCTFail("Block \(block), source frame \(cursor): \(channel[i]) vs \(target)")
                }
                cursor += 1
                if cursor == 68108 { cursor = 131 }
            }
        }
    }

    @MainActor
    func testStreamedStereoBankSwitchesBeyondLookaheadAndRestartsOnNewBoundaries() async throws {
        let source = try wav(sample: -0.5, frames: 76000)
        let inverted = try wav(sample: -0.5, frames: 76000, gain: -2)
        let offset = try wav(sample: -0.25, frames: 76000)
        let mix = try await AuditionMix(files: [.original: source, .preset(.open): inverted, .preset(.snap): offset])
        defer { mix.stop() }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try mix.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        let tracks: [AuditionTrack] = [.original, .preset(.open), .preset(.snap)]
        // Both loops are longer than the decoded PCM cache. Pull faster than
        // real time without asking the transport clock to refill the stream.
        for range in [173..<67512, 1671..<73831] {
            var cursor = range.upperBound - 51
            try mix.scheduleLoop(Int64(range.lowerBound)..<Int64(range.upperBound), from: Int64(cursor))
            try mix.engine.start()
            mix.play(at: nil)
            var wraps = 0
            for block in 0..<980 {
                let slot = block % tracks.count
                XCTAssertTrue(mix.select(tracks[slot], level: slot == 1 ? 0.5 : 1))
                XCTAssertEqual(try mix.engine.renderOffline(1024, to: buffer), .success)
                let samples = try XCTUnwrap(buffer.floatChannelData)
                let base: Float = slot == 2 ? -0.25 : -0.5
                for index in 0..<1024 {
                    let expected = sample(base, frame: cursor) * (slot == 1 ? -1 : 1)
                    guard abs(samples[0][index] - expected) < 0.000001,
                          abs(samples[1][index] - expected) < 0.000001 else {
                        return XCTFail("Track \(slot) block \(block) frame \(cursor) after \(wraps) wraps: \(samples[0][index]) vs \(expected)")
                    }
                    cursor += 1
                    if cursor == range.upperBound {
                        cursor = range.lowerBound
                        wraps += 1
                    }
                }
            }
            XCTAssertGreaterThan(wraps, 12)
            mix.stop()
        }
    }

    @MainActor
    func testShortAuditionLoopsEntireFileThenPlaysToEndWhenCleared() async throws {
        let url = try wav(sample: 0.125, frames: 173)
        let mix = try await AuditionMix(files: [.original: url])
        let transport = AuditionTransport(mix: mix)
        defer { transport.reset() }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try mix.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        XCTAssertThrowsError(try transport.setLoop(0..<(172.0 / 48000)))
        try transport.setLoop(0..<transport.duration)
        try transport.toggle()
        XCTAssertEqual(try mix.engine.renderOffline(512, to: buffer), .success)
        let channel = try XCTUnwrap(buffer.floatChannelData)[0]
        for index in 0..<512 {
            XCTAssertEqual(channel[index], sample(0.125, frame: index % 173), accuracy: 0.000001)
        }
        transport.pause()
        XCTAssertEqual(transport.position, 166.0 / 48000, accuracy: 1e-10)
        try transport.setLoop(nil)
        try transport.toggle()
        XCTAssertEqual(try mix.engine.renderOffline(512, to: buffer), .success)
        transport.update()
        XCTAssertFalse(transport.isPlaying)
        XCTAssertEqual(transport.position, transport.duration)
        try transport.toggle()
        XCTAssertEqual(transport.position, 0)
    }

    @MainActor
    func testMonoSwitchFoldsBothEarsOnNextBlockWithoutRestartingSelection() async throws {
        let source = try wav { channel, frame in
            Float(frame) / 65536 + (channel == 0 ? 0.125 : -0.375)
        }
        let preset = try wav { channel, frame in
            Float(frame) / 32768 + (channel == 0 ? 0.5 : -0.25)
        }
        let mix = try await AuditionMix(files: [.original: source, .preset(.dense): preset])
        defer { mix.stop() }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try mix.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        try mix.engine.start()
        var frame = 1037
        mix.schedule(from: AVAudioFramePosition(frame))
        mix.play(at: nil)

        func check(_ left: Float, _ right: Float) throws {
            XCTAssertEqual(try mix.engine.renderOffline(512, to: buffer), .success)
            let channels = try XCTUnwrap(buffer.floatChannelData)
            for i in 0..<512 {
                let ramp = Float(frame + i) / 65536
                XCTAssertEqual(channels[0][i], ramp + left, accuracy: 0.000001)
                XCTAssertEqual(channels[1][i], ramp + right, accuracy: 0.000001)
            }
            frame += 512
        }

        try check(0.125, -0.375)
        mix.setMono(true)
        try check(-0.125, -0.125)
        XCTAssertTrue(mix.select(.preset(.dense), level: 0.5))
        try check(0.0625, 0.0625)
        mix.setMono(false)
        try check(0.25, -0.125)
        XCTAssertEqual(mix.engine.manualRenderingSampleTime, 2048)
    }

    @MainActor
    func testMetersMeasureSelectedGainBeforeMonoAndConsumeFreshSamplesOnly() async throws {
        let rate = 48000.0
        let original = try wav { channel, frame in
            let sample = Float(0.5 * sin(2 * .pi * 1000 * Double(frame) / rate))
            return channel == 0 ? sample : -sample
        }
        let preset = try wav { _, frame in
            Float(0.5 * sin(2 * .pi * 3000 * Double(frame) / rate))
        }
        let hardLeft = try wav { channel, frame in
            channel == 0 ? Float(0.5 * sin(2 * .pi * 3000 * Double(frame) / rate)) : 0
        }
        let mix = try await AuditionMix(files: [.original: original, .preset(.dense): preset,
                                                 .preset(.wide): hardLeft])
        defer { mix.stop() }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        try mix.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        try mix.engine.start()
        mix.schedule(from: 0)
        mix.play(at: nil)
        mix.setMono(true)
        XCTAssertNil(mix.readMeters())

        func readWindow(_ frequency: Double, peakDB: Double) throws -> AuditionReading {
            for _ in 0..<8 {
                XCTAssertEqual(try mix.engine.renderOffline(512, to: buffer), .success)
            }
            let reading = try XCTUnwrap(mix.readMeters())
            XCTAssertNil(mix.readMeters())
            try assertSpectrum(reading.spectrum, frequency: frequency, peakDB: peakDB)
            return reading
        }

        let inverted = try readWindow(1000, peakDB: -6.02)
        XCTAssertEqual(try XCTUnwrap(inverted.correlation), -1, accuracy: 0.001)
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for i in 0..<512 {
            XCTAssertEqual(channels[0][i], 0, accuracy: 0.000001)
            XCTAssertEqual(channels[1][i], 0, accuracy: 0.000001)
        }
        XCTAssertTrue(mix.select(.preset(.dense), level: 0.5))
        // A partial window must discard the previous bus immediately.
        XCTAssertEqual(try mix.engine.renderOffline(512, to: buffer), .success)
        XCTAssertEqual(try XCTUnwrap(mix.readMeters()?.correlation), 1, accuracy: 0.001)
        let matched = try readWindow(3000, peakDB: -12.04)
        XCTAssertEqual(try XCTUnwrap(matched.correlation), 1, accuracy: 0.001)
        XCTAssertTrue(mix.select(.preset(.wide), level: 1))
        let oneSide = try readWindow(3000, peakDB: -9.03)
        XCTAssertNil(oneSide.correlation)
    }

    @MainActor
    func testSpectrumTracksFrequencyAcrossSampleRates() async throws {
        for (rate, frames) in [(8000.0, 4096), (44100.0, 4096), (96000.0, 8192), (192000.0, 16384)] {
            let source = try wav(rate: rate) { _, frame in
                Float(0.25 * sin(2 * .pi * 1000 * Double(frame) / rate))
            }
            let mix = try await AuditionMix(files: [.original: source])
            defer { mix.stop() }
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
            try mix.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
            try mix.engine.start()
            mix.schedule(from: 0)
            mix.play(at: nil)
            for _ in 0..<(frames / 512) {
                XCTAssertEqual(try mix.engine.renderOffline(512, to: buffer), .success)
            }
            let reading = try XCTUnwrap(mix.readMeters())
            try assertSpectrum(reading.spectrum, frequency: 1000, peakDB: -12.04, rate: rate)
            XCTAssertEqual(try XCTUnwrap(reading.correlation), 1, accuracy: 0.001)
        }
    }

    private func assertSpectrum(_ spectrum: [Double], frequency: Double, peakDB: Double, rate: Double = 48000,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(spectrum.count, 128, file: file, line: line)
        XCTAssertTrue(spectrum.allSatisfy { (-90...0).contains($0) }, file: file, line: line)
        let peak = try XCTUnwrap(spectrum.max(), file: file, line: line)
        let index = try XCTUnwrap(spectrum.firstIndex(of: peak), file: file, line: line)
        let expected = 127 * log(frequency / 20) / log(min(20000, rate * 0.49) / 20)
        XCTAssertEqual(Double(index), expected, accuracy: 1, file: file, line: line)
        // A tone between FFT bins can lose up to 1.42 dB with a Hann window.
        XCTAssertEqual(peak, peakDB, accuracy: 1.5, file: file, line: line)
    }

    private func sample(_ base: Float, frame: Int) -> Float {
        base + Float(frame) / 65_536
    }

    private func wav(sample base: Float, rate: Double = 48000, channels: AVAudioChannelCount = 2,
                     frames: AVAudioFrameCount = 24000, gain: Float = 1) throws -> URL {
        try wav(rate: rate, channels: channels, frames: frames) { _, frame in
            gain * sample(base, frame: frame)
        }
    }

    private func wav(rate: Double = 48000, channels: AVAudioChannelCount = 2,
                     frames: AVAudioFrameCount = 24000, signal: (Int, Int) -> Float) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        let samples = try XCTUnwrap(buffer.floatChannelData)
        buffer.frameLength = frames
        for frame in 0..<Int(frames) {
            for channel in 0..<Int(channels) { samples[channel][frame] = signal(channel, frame) }
        }

        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: Int(channels),
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true
        ])
        try file.write(from: buffer)
        return url
    }
}

extension AuditionMixTests {
    private func events(_ track: AVMusicTrack) -> [String] {
        var result = [String]()
        track.enumerateEvents(in: AVMakeBeatRange(0, 16)) { event, beat, _ in
            let tick = Int((beat.pointee * 480).rounded())
            if let bend = event as? AVMIDIPitchBendEvent {
                result.append("\(tick) bend \(bend.channel) \(bend.value)")
            } else if let cc = event as? AVMIDIControlChangeEvent {
                result.append("\(tick) cc\(cc.messageType.rawValue) \(cc.channel) \(cc.value)")
            } else if let note = event as? AVMIDINoteEvent {
                result.append("\(tick) note \(note.key) \(note.velocity)")
            }
        }
        return result.sorted()
    }

    func testControlChaseCycleWrapAndSelectiveRefresh() throws {
        let engine = AVAudioEngine()
        let sequence = AVAudioSequencer(audioEngine: engine)
        let track = sequence.createAndAppendTrack()
        let window = PlaybackWindow(end: 3840, start: 480, cycle: 480..<960, leadInBeats: 0)
        var part = MIDITrack(notes: [MIDINote(pitch: 69, startTick: 480), MIDINote(pitch: 72, startTick: 720)])
        part.controls = [.init(tick: 120, kind: .bend, value: -256),
                         .init(tick: 720, kind: .modulation, value: 75),
                         .init(tick: 840, kind: .bend, value: 8191),
                         .init(tick: 960, kind: .modulation, value: 9)]
        window.write(part, to: track)
        XCTAssertTrue(track.isLoopingEnabled)
        XCTAssertEqual(track.loopRange.length, 1)
        let initial = events(track)
        XCTAssertEqual(initial, ["0 bend 0 7936", "0 bend 1 7936", "0 cc1 0 0", "0 cc1 1 0",
                                 "0 note 69 96", "240 cc1 0 75", "240 cc1 1 75", "240 note 72 96",
                                 "360 bend 0 16383", "360 bend 1 16383"].sorted())
        XCTAssertEqual(window.expression(part, at: 480), MIDIExpression(bend: -256))
        XCTAssertEqual(window.expression(part, at: 840), MIDIExpression(bend: 8191, modulation: 75))
        XCTAssertEqual(window.expression(part, at: 960), MIDIExpression(bend: -256))
        var notesOnly = part
        notesOnly.controls = []
        window.replace(part, with: notesOnly, on: track)
        XCTAssertEqual(events(track), ["0 note 69 96", "240 note 72 96"])
        window.replace(notesOnly, with: part, on: track)
        XCTAssertEqual(events(track), initial)
        var updated = part
        updated.notes[1].velocity = 44
        window.replace(part, with: updated, on: track)
        XCTAssertEqual(events(track), initial.map { $0 == "240 note 72 96" ? "240 note 72 44" : $0 })
    }

    func testControllerSeekAndCountInOffsets() {
        let engine = AVAudioEngine()
        let sequence = AVAudioSequencer(audioEngine: engine)
        var part = MIDITrack()
        part.controls = [.init(tick: 0, kind: .modulation, value: 120),
                         .init(tick: 240, kind: .bend, value: -8192),
                         .init(tick: 480, kind: .bend, value: 0)]
        let seek = PlaybackWindow(end: 1920, start: 300, cycle: nil, leadInBeats: 0)
        let track = sequence.createAndAppendTrack()
        seek.write(part, to: track)
        XCTAssertEqual(events(track), ["0 bend 0 0", "0 bend 1 0", "0 cc1 0 120", "0 cc1 1 120",
                                       "180 bend 0 8192", "180 bend 1 8192"])
        let countIn = PlaybackWindow(end: 1920, start: 0, cycle: nil, leadInBeats: 1)
        let padded = sequence.createAndAppendTrack()
        countIn.write(part, to: padded)
        XCTAssertEqual(events(padded), ["480 cc1 0 120", "480 cc1 1 120", "720 bend 0 0", "720 bend 1 0",
                                        "960 bend 0 8192", "960 bend 1 8192"])
    }

    func testWAVPitchBendChangesASustainedNoteAndReturnsToCenter() throws {
        var song = MIDIComposition(bars: 1, notes: [MIDINote(pitch: 69, startTick: 0, durationTicks: 1680)])
        song.current.program = 80
        song.current.controls = [.init(tick: 480, kind: .bend, value: 8191),
                                 .init(tick: 960, kind: .bend, value: 0)]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try MIDITransport.renderWAV(song, to: url)
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192))
        // Measure the strongest frequency around A4, away from each wheel transition.
        func peak(at frame: AVAudioFramePosition) throws -> Int {
            file.framePosition = frame
            try file.read(into: buffer)
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            var strongest = 0.0
            var frequency = 0
            for hz in 380...540 {
                let coefficient = 2 * cos(2 * Double.pi * Double(hz) / file.processingFormat.sampleRate)
                var recent = 0.0
                var prior = 0.0
                for i in 0..<Int(buffer.frameLength) {
                    let next = Double(samples[i]) + coefficient * recent - prior
                    prior = recent
                    recent = next
                }
                let power = recent * recent + prior * prior - coefficient * recent * prior
                if power > strongest { strongest = power; frequency = hz }
            }
            return frequency
        }
        let before = try peak(at: 8000)
        let bent = try peak(at: 30000)
        let after = try peak(at: 52000)
        XCTAssertTrue((425...455).contains(before), "Expected A4, measured \(before) Hz")
        XCTAssertGreaterThan(bent, before + 20)
        XCTAssertLessThanOrEqual(abs(after - before), 4)
    }
}

extension AuditionMixTests {
    @MainActor
    func testVoiceSwitchRestartsHeldNoteAndKeepsOtherTracksRelease() async throws {
        var song = MIDIComposition(bars: 4, notes: [MIDINote(pitch: 69, startTick: 0, durationTicks: 1440)])
        song.current.controls = [.init(tick: 0, kind: .bend, value: 2048)]
        song.tracks.append(MIDITrack(program: 80))
        song.outputVolume = 0
        let first = song.current.id
        let second = song.tracks[1].id
        let transport = MIDITransport()
        try transport.play(song)
        defer { transport.stop() }
        let levels = transport.levels

        func sampleFreshPeaks() async throws {
            // Drain peaks from the previous instrument and allow a fresh block through.
            for _ in 0..<60 { levels.update() }
            try await Task.sleep(for: .milliseconds(200))
            transport.update()
            XCTAssertTrue(transport.isPlaying)
            XCTAssertTrue(transport.levels === levels)
        }

        try await sampleFreshPeaks()
        let initial = song
        song.tracks[1].notes = [MIDINote(pitch: 60, startTick: 0, durationTicks: 1440)]
        try transport.synchronize(from: initial, to: song)
        let inserted = song
        song.current.program = 80
        try transport.synchronize(from: inserted, to: song)
        try await Task.sleep(for: .milliseconds(150))
        try await sampleFreshPeaks()
        XCTAssertGreaterThan(levels.tracks[first]?.left ?? 0, 0.001)
        let other = try XCTUnwrap(levels.tracks[second]?.left)
        XCTAssertGreaterThan(other, 0.001)

        // Both held notes now use channel 1. Only the first track changes voice again.
        let previous = song
        song.current.program = 81
        song.notes[0].durationTicks = 4800
        try transport.synchronize(from: previous, to: song)
        try await Task.sleep(for: .milliseconds(1600))
        try await sampleFreshPeaks()
        XCTAssertGreaterThan(transport.tick(bpm: song.bpm), 1440)
        XCTAssertGreaterThan(levels.tracks[first]?.left ?? 0, 0.001)
        XCTAssertLessThan(levels.tracks[second]?.left ?? 1, other * 0.20)
    }
}

extension AuditionMixTests {
    func testMutedLoopKeepsEditableNotesAndControllersWhenFlattened() {
        var block = MIDIRegion(startTick: 480, durationTicks: 1440)
        block.loopPeriod = 480
        block.isMuted = true
        var muted = MIDINote(pitch: 72, startTick: 660, durationTicks: 60)
        muted.isMuted = true
        var part = MIDITrack(notes: [
            MIDINote(pitch: 60, startTick: 0, durationTicks: 240),
            MIDINote(pitch: 69, startTick: 480, durationTicks: 120), muted,
            MIDINote(pitch: 64, startTick: 2160, durationTicks: 120)
        ])
        part.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 480), block,
                             MIDIRegion(startTick: 2160, durationTicks: 480)]
        part.controls = [.init(tick: 0, kind: .bend, value: 300),
                         .init(tick: 600, kind: .bend, value: 2200),
                         .init(tick: 720, kind: .modulation, value: 60),
                         .init(tick: 1920, kind: .bend, value: 0),
                         .init(tick: 2160, kind: .modulation, value: 45)]
        let expanded = part.expandedControls
        let audible = [part.controls[0], part.controls[4]]
        XCTAssertEqual(part.playbackNotes.map(\.startTick), [0, 2160])
        XCTAssertEqual(part.playbackControls, audible)
        XCTAssertEqual(part.expandedNotes.count, 8)
        XCTAssertEqual(expanded.filter { $0.value == 2200 }.map(\.tick), [600, 1080, 1560])
        part.makeLoopEditable(block.id)
        XCTAssertEqual(part.notes.filter(\.isMuted).map(\.startTick), [660, 1140, 1620])
        XCTAssertEqual(part.controls, expanded)
        XCTAssertEqual(part.playbackControls, audible)
        part.regionLayout?[1].isMuted = false
        XCTAssertEqual(part.playbackNotes.map(\.startTick), [0, 480, 960, 1440, 2160])
        XCTAssertEqual(part.playbackControls, expanded)
    }

    func testMutedRegionSeekKeepsFollowingAttackAndRemovesChasedEvents() {
        let engine = AVAudioEngine()
        let sequence = AVAudioSequencer(audioEngine: engine)
        let track = sequence.createAndAppendTrack()
        let window = PlaybackWindow(end: 1920, start: 240, cycle: 240..<960, leadInBeats: 0)
        var part = MIDITrack(notes: [MIDINote(pitch: 69, startTick: 0, durationTicks: 480),
                                     MIDINote(pitch: 72, startTick: 480, durationTicks: 120)])
        part.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 480),
                             MIDIRegion(startTick: 480, durationTicks: 480)]
        part.controls = [.init(tick: 0, kind: .bend, value: 900),
                         .init(tick: 480, kind: .bend, value: -256)]
        let original = part
        window.write(part, to: track)
        let initial = events(track)
        part.regionLayout?[0].isMuted = true
        window.replace(original, with: part, on: track, previousWindow: window)
        XCTAssertTrue(window.held(part, at: 300).isEmpty)
        XCTAssertEqual(window.expression(part, at: 300), MIDIExpression())
        XCTAssertEqual(events(track), ["0 bend 0 8192", "0 bend 1 8192", "240 bend 0 7936",
                                       "240 bend 1 7936", "240 note 72 96"].sorted())
        window.replace(part, with: original, on: track, previousWindow: window)
        XCTAssertEqual(events(track), initial)
    }

    func testWAVSkipsMutedNotesAndRegionsButPlaysFollowingAttack() throws {
        var song = MIDIComposition(bpm: 120, bars: 1, notes: [
            MIDINote(pitch: 60, startTick: 0, durationTicks: 480),
            MIDINote(pitch: 64, startTick: 480, durationTicks: 480),
            MIDINote(pitch: 69, startTick: 960, durationTicks: 480)
        ])
        song.current.program = 80
        song.notes[0].isMuted = true
        song.current.regionLayout = (0..<3).map { MIDIRegion(startTick: $0 * 480, durationTicks: 480) }
        song.current.regionLayout?[1].isMuted = true
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try MIDITransport.renderWAV(song, to: url)
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192))
        func peak(_ frame: AVAudioFramePosition) throws -> Float {
            file.framePosition = frame
            try file.read(into: buffer)
            let samples = try XCTUnwrap(buffer.floatChannelData?[0])
            return (0..<Int(buffer.frameLength)).reduce(Float.zero) { max($0, abs(samples[$1])) }
        }
        XCTAssertLessThan(try peak(5000), 0.0001)
        XCTAssertLessThan(try peak(27050), 0.0001)
        XCTAssertGreaterThan(try peak(49100), 0.001)
    }

    @MainActor
    func testLiveNoteAndRegionMuteReleaseAndRestartHeldVoice() async throws {
        var song = MIDIComposition(bars: 4, notes: [MIDINote(pitch: 69, startTick: 0, durationTicks: 5760)])
        song.current.program = 80
        song.current.regionLayout = [MIDIRegion(start: 0, bars: 3)]
        song.current.controls = [.init(tick: 0, kind: .bend, value: 2048)]
        song.outputVolume = 0
        let id = song.current.id
        let transport = MIDITransport()
        try transport.play(song)
        defer { transport.stop() }
        let levels = transport.levels

        func freshPeak() async throws -> Float {
            try await Task.sleep(for: .milliseconds(320))
            for _ in 0..<60 { levels.update() }
            try await Task.sleep(for: .milliseconds(180))
            transport.update()
            XCTAssertTrue(transport.isPlaying)
            XCTAssertTrue(transport.levels === levels)
            return try XCTUnwrap(levels.tracks[id]?.left)
        }

        let initial = try await freshPeak()
        XCTAssertGreaterThan(initial, 0.001)
        for region in [false, true] {
            for mute in [true, false] {
                let before = song
                if region { song.current.regionLayout?[0].isMuted = mute }
                else { song.notes[0].isMuted = mute }
                try transport.synchronize(from: before, to: song)
                let peak = try await freshPeak()
                if mute { XCTAssertLessThan(peak, initial * 0.1) }
                else { XCTAssertGreaterThan(peak, 0.001) }
            }
        }
    }
}

extension AuditionMixTests {
    @MainActor
    func testLiveRegionSoloFromSilentCycleRestoresInstrumentsAndStem() async throws {
        var song = MIDIComposition(bpm: 120, bars: 2)
        song.tracks = [60, 67].map { pitch in
            var part = MIDITrack(notes: [MIDINote(pitch: pitch, startTick: 0, durationTicks: 480)])
            part.program = 80
            part.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 480)]
            return part
        }
        let url = try wav(sample: 0.25)
        try song.addStems([AudioStem.read(url, at: 0)])
        song.outputVolume = 0
        let ids = song.tracks.map(\.id) + [song.stems[0].id]
        var silent = song
        silent.tracks[0].regionLayout?[0].isMuted = true
        silent.tracks[1].notes[0].isMuted = true
        silent.stems[0].muted = true
        let transport = MIDITransport()
        try transport.play(silent, cycle: 0..<480, metronome: true)
        defer { transport.stop() }
        let levels = transport.levels

        func checkMix(_ audible: Set<UUID>, line: UInt = #line) async throws {
            try await Task.sleep(for: .milliseconds(180))
            for _ in 0..<60 { levels.update() }
            try await Task.sleep(for: .milliseconds(220))
            transport.update()
            XCTAssertTrue(transport.isPlaying)
            XCTAssertTrue(transport.levels === levels)
            for (index, id) in ids.enumerated() {
                let peak = try XCTUnwrap(levels.tracks[id]?.left)
                let name = index == 2 ? "stem" : "instrument \(index + 1)"
                if audible.contains(id) { XCTAssertGreaterThan(peak, 0.001, "Expected sound on \(name)", line: line) }
                else { XCTAssertLessThan(peak, 0.0001, "Expected silence on \(name)", line: line) }
            }
        }

        try await checkMix([])
        var first = song
        first.tracks[1].muted = true
        first.stems[0].muted = true
        try transport.synchronize(from: silent, to: first)
        try await checkMix([ids[0]])
        var second = song
        second.tracks[0].regionLayout?[0].isMuted = true
        second.stems[0].muted = true
        try transport.synchronize(from: first, to: second)
        try await checkMix([ids[1]])
        try transport.synchronize(from: second, to: song)
        try await checkMix(Set(ids))
    }
}

extension AuditionMixTests {
    func testCycleRetriggersOnlySoundingPitchesAtNonzeroStart() {
        let loop = PlaybackWindow(end: 1920, start: 480, cycle: 480..<960, leadInBeats: 0)
        let linear = PlaybackWindow(end: 1920, start: 480, cycle: nil, leadInBeats: 0)
        var muted = MIDINote(pitch: 67, startTick: 480, durationTicks: 120)
        muted.isMuted = true
        var part = MIDITrack(notes: [
            MIDINote(pitch: 55, startTick: 240, durationTicks: 240),
            MIDINote(pitch: 60, startTick: 360, durationTicks: 240),
            MIDINote(pitch: 64, startTick: 480, durationTicks: 120),
            muted,
            MIDINote(pitch: 72, startTick: 481, durationTicks: 120)
        ])
        part.regionLayout = [MIDIRegion(startTick: 240, durationTicks: 720)]

        XCTAssertEqual(loop.retriggeredPitches(part), [60, 64])
        XCTAssertTrue(linear.retriggeredPitches(part).isEmpty)
        part.regionLayout?[0].isMuted = true
        XCTAssertTrue(loop.retriggeredPitches(part).isEmpty)
    }
}

final class ArrangementMeterTests: XCTestCase {
    func testBeatSnappingZoomAndPartialDivisions() {
        let meter = MIDIMeter(6, 8)
        let view = ArrangementViewport(bars: 2, width: 720, meter: meter)
        XCTAssertEqual(view.beatTick(at: 300), 1200)
        XCTAssertEqual(view.beatTick(at: 720), 2640)
        XCTAssertEqual(view.xForTick(1440), 360)
        XCTAssertEqual(view.tickWidth(240), 60)
        XCTAssertEqual(view.zoomed(to: 1, at: 300).span, 1.0 / 6, accuracy: 1e-8)
        XCTAssertEqual(view.fitting(1440..<2880).visible, 1..<2)
        XCTAssertEqual(view.fitting(1440..<2880).meter, meter)
        XCTAssertEqual(ArrangementSnap.beat.step(barWidth: 120, division: 120, meter: meter), 240)
        XCTAssertEqual(ArrangementSnap.smart.step(barWidth: 120, division: 120, meter: meter), 240)
        XCTAssertEqual(ArrangementSnap.bar.step(barWidth: 120, division: 120, meter: meter), 1440)

        let odd = ArrangementViewport(bars: 2, width: 600, meter: MIDIMeter(5, 8))
        XCTAssertEqual(odd.selection(from: 270, to: 297, step: 480), 960..<1200)
        XCTAssertEqual(odd.snappedTick(at: 301, step: 480), 1200)
        XCTAssertEqual(odd.selection(from: 600, to: 600, step: 480), 2160..<2400)
    }

    func testStemMoveRejectsRegionLongerThanAvailableBars() {
        let region = AudioRegion(startTick: 0, firstFrame: 0, endFrame: 1920)
        XCTAssertEqual(region.edited(.move, by: 1, scale: 1, frames: 1920, bars: 1,
                                     minimum: 120, meter: MIDIMeter(3, 4)), region)
    }

    func testStemBoundsFollowMeterWithoutChangingSourceSpeed() throws {
        let meter = MIDIMeter(3, 4)
        var song = MIDIComposition(bpm: 120, bars: 1, meter: meter)
        let part = AudioRegion(startTick: 0, firstFrame: 0, endFrame: 72_000)
        let stem = AudioStem(name: "Test", bookmark: Data([1]), scoped: false, rate: 48_000,
                             frames: 72_000, peaks: Data([0]), regions: [part])
        let scale = stem.framesPerTick(song.bpm)
        XCTAssertEqual(part.duration(scale), 1440)
        XCTAssertTrue(stem.isValid(bpm: song.bpm, bars: 1, meter: meter))
        XCTAssertFalse(stem.isValid(bpm: song.bpm, bars: 1, meter: MIDIMeter(5, 8)))
        XCTAssertEqual(part.edited(.move, by: 480, scale: scale, frames: stem.frames, bars: 1,
                                   minimum: 120, meter: meter), part)
        try song.addStems([stem])
        XCTAssertEqual(song.requiredBars(at: 120), 1)
        XCTAssertEqual(song.requiredBars(at: 121), 2)
        try song.editAudio(part.id, .duplicate)
        XCTAssertEqual(song.bars, 2)
        XCTAssertEqual(song.stems[0].regions.last?.startTick, 1440)
    }

    func testChordPlacementAndFollowerUseProjectBarLength() throws {
        let meter = MIDIMeter(5, 4)
        var song = MIDIComposition(bars: 1, meter: meter)
        let blocks = try XCTUnwrap(ChordBlock.progression("C G", startingAt: 0, length: meter.barTicks, meter: meter))
        XCTAssertTrue(song.writeChords(blocks))
        XCTAssertEqual(song.bars, 2)
        XCTAssertEqual(song.chordInstrument(blocks).meter, meter)
        song.addAccompaniment(.pulse)
        XCTAssertEqual(song.current.meter, meter)
        XCTAssertEqual(song.requiredBars(at: song.bpm), 2)
        XCTAssertEqual(Set(song.current.notes.map(\.startTick)).count, 10)
        let last = 1023 * meter.barTicks
        XCTAssertNotNil(ChordBlock.progression("F", startingAt: last, length: meter.barTicks, meter: meter))
        XCTAssertNil(ChordBlock.progression("F G", startingAt: last, length: meter.barTicks, meter: meter))
    }
}

extension ArrangementMeterTests {
    func testSixEightClicksAccentDownbeatsAndAlignWithPaddedNotes() throws {
        let meter = MIDIMeter(6, 8)
        let song = MIDIComposition(bars: 2, notes: [
            MIDINote(pitch: 60, startTick: 0), MIDINote(pitch: 64, startTick: 1440)
        ], meter: meter)
        let (engine, sequence, _) = try MIDITransport.makeGraph(song, leadInBeats: 6)
        defer { engine.stop() }
        let instrument = try XCTUnwrap(sequence.tracks.first)
        let click = try MIDITransport.addClick(to: sequence, engine: engine, range: 0..<song.endTick,
                                               loop: false, countIn: 6, meter: meter)
        let range = AVMakeBeatRange(0, 12)
        var attacks = [Double]()
        instrument.enumerateEvents(in: range) { event, time, _ in
            if event is AVMIDINoteEvent { attacks.append(time.pointee) }
        }
        XCTAssertEqual(attacks, [3, 6])
        var beats = [Double]()
        var accents = [Double]()
        click.enumerateEvents(in: range) { event, time, _ in
            guard let note = event as? AVMIDINoteEvent else { return }
            beats.append(time.pointee)
            if note.key == 76 { accents.append(time.pointee) }
            XCTAssertEqual(note.velocity, note.key == 76 ? 110 : 84)
        }
        XCTAssertEqual(beats, (0..<18).map { Double($0) / 2 })
        XCTAssertEqual(accents, [0, 3, 6])
        XCTAssertEqual(click.lengthInBeats, 9, accuracy: 0.001)
    }

    @MainActor
    func testSevenEightCountInUsesEighthNotesAndProtectsCaptureCursor() async throws {
        var song = MIDIComposition(bpm: 210, bars: 6, meter: MIDIMeter(7, 8))
        song.outputVolume = 0
        let transport = MIDITransport()
        defer { transport.stop() }
        let start = 3360
        transport.seek(to: start, in: song)
        try transport.play(song, metronome: true, countIn: 14)
        XCTAssertEqual(transport.remainingBeats, 14)
        XCTAssertNil(transport.performanceTick(bpm: song.bpm))
        transport.pause()
        XCTAssertEqual(transport.tick(bpm: song.bpm), start)

        try transport.play(song, countIn: 7)
        XCTAssertEqual(transport.remainingBeats, 7)
        XCTAssertNil(transport.captureTick(bpm: song.bpm))
        let began = ProcessInfo.processInfo.systemUptime
        while transport.remainingBeats > 0 && ProcessInfo.processInfo.systemUptime - began < 3 {
            try await Task.sleep(for: .milliseconds(20))
            transport.update()
        }
        // Seven eighth notes at 210 quarter notes per minute take one second.
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        XCTAssertEqual(elapsed, 1, accuracy: 0.35)
        let captured = try XCTUnwrap(transport.captureTick(bpm: song.bpm))
        XCTAssertGreaterThanOrEqual(captured, start)
        XCTAssertLessThan(captured, start + 240)
    }

    @MainActor
    func testChangingMeterDuringSustainPreservesVoiceAndTransportClock() async throws {
        var song = MIDIComposition(bpm: 120, bars: 8, notes: [
            MIDINote(pitch: 69, startTick: 0, durationTicks: 7680)
        ])
        song.current.program = 80
        song.outputVolume = 0
        let id = song.current.id
        let transport = MIDITransport()
        try transport.play(song, metronome: true)
        defer { transport.stop() }
        let levels = transport.levels
        try await Task.sleep(for: .milliseconds(350))
        transport.update()
        XCTAssertGreaterThan(try XCTUnwrap(levels.tracks[id]?.left), 0.001)
        for meter in [MIDIMeter(6, 8), MIDIMeter(3, 4), MIDIMeter(7, 8)] {
            let before = song
            XCTAssertTrue(song.changeMeter(meter))
            let tick = transport.tick(bpm: song.bpm)
            let began = ProcessInfo.processInfo.systemUptime
            try transport.synchronize(from: before, to: song)
            XCTAssertTrue(transport.isPlaying)
            XCTAssertTrue(transport.levels === levels)
            XCTAssertEqual(transport.tick(bpm: song.bpm), tick, accuracy: 50)
            // Clear the previous peak before checking that the sustained voice is still sounding.
            try await Task.sleep(for: .milliseconds(180))
            for _ in 0..<60 { levels.update() }
            try await Task.sleep(for: .milliseconds(220))
            transport.update()
            let elapsed = ProcessInfo.processInfo.systemUptime - began
            let advanced = transport.tick(bpm: song.bpm) - tick
            XCTAssertEqual(Double(advanced), elapsed * 960, accuracy: 60)
            XCTAssertGreaterThan(try XCTUnwrap(levels.tracks[id]?.left), 0.001)
        }
    }
}

extension ArrangementMeterTests {
    func testLoopBudgetRejectsExcessBeforeMovingResetsOrChangingLayout() {
        let block = MIDIRegion(startTick: 0, durationTicks: 1)
        var part = MIDITrack(notes: [MIDINote(pitch: 60, startTick: 0, durationTicks: 1)],
                             regionLayout: [block])
        part.controls = [.init(tick: 1, kind: .bend, value: 0)]
        let original = part
        let exact = MIDIComposition.loopEventLimit + 1
        XCTAssertFalse(part.setLoop(block.id, until: exact + 1, limit: 1024))
        XCTAssertEqual(part, original)
        XCTAssertTrue(part.setLoop(block.id, until: exact, limit: 1024))
        XCTAssertEqual(part.regions.first?.endTick, exact)
        XCTAssertEqual(part.controls.first?.tick, exact)
        XCTAssertTrue(part.setLoop(block.id, until: nil, limit: 1024))
        XCTAssertEqual(part, original)
    }

    func testProjectRejectsExcessiveLoopsAndInvalidBoundsWithoutExpanding() throws {
        var song = MIDIComposition(bars: 1024, meter: MIDIMeter(16, 2))
        var block = MIDIRegion(startTick: 0, durationTicks: song.endTick)
        block.loopPeriod = 1
        song.notes = [MIDINote(pitch: 60, startTick: 0, durationTicks: 1)]
        song.current.regionLayout = [block]
        XCTAssertFalse(song.hasSafeLoopExpansion)
        XCTAssertThrowsError(try MIDIProject(song).data())
        let invalid = try JSONEncoder().encode(MIDIProject(song))
        XCTAssertThrowsError(try MIDIProject.read(invalid))
        block.startTick = Int.max
        song.current.regionLayout = [block]
        XCTAssertFalse(song.hasSafeLoopExpansion)
        block.startTick = 0
        block.loopPeriod = 0
        song.current.regionLayout = [block]
        XCTAssertFalse(song.hasSafeLoopExpansion)
    }

    func testLoopBudgetCountsControllerResetsAndAcceptsNormalLongProject() throws {
        var song = MIDIComposition(bars: 1024, meter: MIDIMeter(16, 2))
        let block = MIDIRegion(startTick: 0, durationTicks: 48)
        song.current.regionLayout = [block]
        song.current.controls = [.init(tick: 10, kind: .modulation, value: 90)]
        let original = song
        XCTAssertFalse(song.current.setLoop(block.id, until: song.endTick, limit: song.bars))
        XCTAssertEqual(song, original)

        song.current.resizeRegion(block.id, bars: 1, limit: song.bars)
        XCTAssertTrue(song.current.setLoop(block.id, until: song.endTick, limit: song.bars))
        XCTAssertEqual(song.current.playbackControls.count, 2047)
        XCTAssertEqual(song.current.playbackControls.last?.tick, 1023 * song.meter.barTicks + 10)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testCombinedLoopBudgetRejectsToggleAndCopyAtomically() throws {
        var song = MIDIComposition(bars: 1024, meter: MIDIMeter(16, 2))
        let block = MIDIRegion(startTick: 0, durationTicks: 48)
        song.notes = [MIDINote(pitch: 60, startTick: 0, durationTicks: 48)]
        song.current.regionLayout = [block]
        var other = song.current
        other.id = UUID()
        other.regionLayout = [MIDIRegion(startTick: 0, durationTicks: 48)]
        song.tracks.append(other)
        let first = RegionKey(track: song.current.id, region: block.id)
        let second = RegionKey(track: other.id, region: other.regions[0].id)
        let original = song
        XCTAssertFalse(song.toggleLoops([first, second]))
        XCTAssertEqual(song, original)
        XCTAssertTrue(song.toggleLoops([first]))
        song.tracks[1] = MIDITrack()
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: [first]))
        let looped = song
        XCTAssertNil(song.placeGroup(group, delta: 0, rows: 1, copy: true))
        XCTAssertEqual(song, looped)
    }
}

extension AuditionMixTests {
    func testOfflineStemsSkipMissingFilesOnlyWhenExcludedFromTheMix() throws {
        let missing = try wav(sample: 0.125)
        var song = MIDIComposition(bars: 1)
        song.stems = try [AudioStem.read(missing, at: 0), AudioStem.read(wav(sample: 0.25), at: 0)]
        try FileManager.default.removeItem(at: missing)

        func offlineIDs() throws -> [UUID] {
            try StemPlayer.attach(to: AVAudioEngine(), song: song, levels: MixerLevels(offline: true)).map(\.id)
        }
        XCTAssertThrowsError(try offlineIDs())
        song.stems[0].muted = true
        XCTAssertEqual(try offlineIDs(), [song.stems[1].id])
        song.stems[0].muted = false
        song.stems[1].solo = true
        XCTAssertEqual(try offlineIDs(), [song.stems[1].id])
        song.stems[1].solo = false
        song.current.solo = true
        XCTAssertTrue(try offlineIDs().isEmpty)
        song.stems[0].solo = true
        XCTAssertThrowsError(try offlineIDs())
        song.stems[0].muted = true
        XCTAssertTrue(try offlineIDs().isEmpty)
    }

    func testLiveMutedStemCanRejoinWithoutReopeningItsFile() throws {
        var song = MIDIComposition(bars: 1)
        song.stems = [try AudioStem.read(wav(sample: 0.125), at: 0)]
        song.stems[0].muted = true
        let engine = AVAudioEngine()
        let players = try StemPlayer.attach(to: engine, song: song)
        let player = try XCTUnwrap(players.first)
        XCTAssertEqual(player.node.volume, 0)
        song.stems[0].muted = false
        StemPlayer.mix(players, song: song)
        XCTAssertEqual(player.node.volume, 1)
    }

    func testTempoMapStemEditsPreserveSourceFramesAcrossChange() throws {
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.tempoEvents = [MIDITempoPoint(tick: 480, bpm: 60)]
        let stem = try AudioStem.read(wav(sample: 0.125), at: 240)
        let part = try XCTUnwrap(stem.regions.first)
        let grid = AudioFrameGrid(rate: stem.rate, tempoMap: song.tempoMap)
        XCTAssertEqual(part.duration(grid), 360)
        XCTAssertEqual(part.frame(at: 480, grid: grid), 12_000)
        XCTAssertEqual(part.frame(at: 540, grid: grid), 18_000)
        let left = part.edited(.left, by: 300, grid: grid, frames: stem.frames, bars: 1, minimum: 60)
        XCTAssertEqual(left.startTick, 540)
        XCTAssertEqual(left.firstFrame, 18_000)
        XCTAssertEqual(left.duration(grid), 60)
        let right = part.edited(.right, by: -60, grid: grid, frames: stem.frames, bars: 1, minimum: 60)
        XCTAssertEqual(right.endFrame, 18_000)
        let moved = part.edited(.move, by: 2000, grid: grid, frames: stem.frames, bars: 1, minimum: 60)
        XCTAssertEqual(moved.startTick, 1680)
        XCTAssertEqual(moved.duration(grid), 240)

        try song.addStems([stem])
        let tail = try XCTUnwrap(song.editAudio(part.id, .split(540)))
        XCTAssertEqual(song.stems[0].regions.map(\.firstFrame), [0, 18_000])
        XCTAssertEqual(song.stems[0].playbackRegions(tempoMap: song.tempoMap), stem.regions)
        try song.editAudio(part.id, .delete)
        try song.editAudio(tail, .restore)
        XCTAssertEqual(song.stems[0].regions[0].startTick, part.startTick)
        try song.editAudio(tail, .duplicate)
        XCTAssertEqual(song.stems[0].regions.last?.startTick, 600)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
    }

    func testTempoMapStemPlaybackUsesMappedSeekCycleAndLeadIn() throws {
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.tempoEvents = [MIDITempoPoint(tick: 480, bpm: 60)]
        try song.addStems([AudioStem.read(wav(sample: 0.125), at: 240)])
        let seek = try XCTUnwrap(StemPlayer.attach(to: AVAudioEngine(), song: song, origin: 540).first)
        XCTAssertEqual(seek.offset, 18_000)
        XCTAssertEqual(seek.count, 6_000)
        let cycle = try XCTUnwrap(StemPlayer.attach(to: AVAudioEngine(), song: song, cycle: 0..<1440).first)
        XCTAssertEqual(cycle.cycleFrames, 120_000)
        let lead = try XCTUnwrap(StemPlayer.attach(to: AVAudioEngine(), song: song, origin: -240,
                                                  elapsedTicks: 780).first)
        XCTAssertEqual(lead.delay, 24_000)
        XCTAssertTrue(try StemPlayer.attach(to: AVAudioEngine(), song: song, origin: -240,
                                            elapsedTicks: 840).isEmpty)
    }

    func testTempoMapBoundsUseCandidateTempoAndLastEvent() throws {
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.tempoEvents = [MIDITempoPoint(tick: 480, bpm: 240)]
        let clip = AudioRegion(startTick: 0, firstFrame: 0, endFrame: 60_000)
        let stem = AudioStem(name: "Test", bookmark: Data([1]), scoped: false, rate: 48_000,
                             frames: 60_000, peaks: Data([0]), regions: [clip])
        try song.addStems([stem])
        XCTAssertEqual(song.requiredBars(at: 120), 1)
        XCTAssertEqual(song.requiredBars(at: 240), 2)
        song.tempoEvents.append(MIDITempoPoint(tick: 3840, bpm: 90))
        XCTAssertEqual(song.requiredBars(at: 120), 3)
    }

    func testTempoMapBouncePositionsAudioWithoutStretchingIt() throws {
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.tempoEvents = [MIDITempoPoint(tick: 480, bpm: 60)]
        try song.addStems([AudioStem.read(wav(sample: 0.125), at: 720)])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try MIDITransport.renderWAV(song, to: url)
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)))
        try file.read(into: buffer)
        let channel = try XCTUnwrap(buffer.floatChannelData)[0]
        let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        let first = try XCTUnwrap(samples.firstIndex { abs($0) > 0.01 })
        let last = try XCTUnwrap(samples.lastIndex { abs($0) > 0.01 })
        XCTAssertEqual(first, 44_100, accuracy: 64)
        XCTAssertEqual(last - first + 1, 22_050, accuracy: 128)
    }
}

extension AuditionMixTests {
    func testStoppedRecallMapsPedalNotesAndExpressionThroughTempoChanges() throws {
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.tempoEvents = [.init(tick: 480, bpm: 60), .init(tick: 720, bpm: 240)]
        var buffer = MIDIFlashback()
        func send(_ event: MIDITake.Event, _ time: Double) {
            buffer.receive(event, now: time, bpm: song.bpm, tick: nil, cycle: nil)
        }
        send(.control(.bend, -512), 0)
        send(.pedal(true), 0.5)
        send(.press(60, 100), 1)
        send(.lift(60), 1.125)
        send(.control(.modulation, 80), 1.25)
        send(.press(64, 75), 1.375)
        send(.control(.bend, 1024), 1.75)
        send(.pedal(false), 1.875)
        send(.lift(64), 2)
        send(.control(.bend, 0), 2.25)

        let timed = buffer.recall(now: 2.25, tick: nil, playhead: 240, timed: true, tempoMap: song.tempoMap)
        let notes = try XCTUnwrap(timed.notes.first)
        XCTAssertEqual(notes.map(\.startTick), [240, 540])
        XCTAssertEqual(notes.map(\.durationTicks), [720, 660])
        XCTAssertEqual(timed.controls, [[
            .init(tick: 240, kind: .bend, value: -512),
            .init(tick: 480, kind: .modulation, value: 80),
            .init(tick: 720, kind: .bend, value: 1024)
        ]])
        XCTAssertNotNil(song.insertFlashback(timed.notes, controls: timed.controls))
        XCTAssertEqual(song.current.controls.last, .init(tick: 1200, kind: .modulation, value: 0))

        let stack = buffer.recall(now: 2.25, tick: nil, playhead: 480, timed: false, tempoMap: song.tempoMap)
        XCTAssertEqual(stack.notes[0].map(\.startTick), [480, 480])
        XCTAssertEqual(stack.notes[0].map(\.durationTicks), [1, 1])
        XCTAssertEqual(stack.controls, [[.init(tick: 480, kind: .bend, value: -512)]])
    }

    func testStoppedRecallRetainsSubtickTimingAndRebasesAtDestinationTempo() {
        var buffer = MIDIFlashback()
        buffer.receive(.press(60, 70), now: 1, bpm: 4, tick: nil, cycle: nil)
        buffer.receive(.control(.bend, 2048), now: 1.005, bpm: 4, tick: nil, cycle: nil)
        buffer.receive(.lift(60), now: 1.01, bpm: 4, tick: nil, cycle: nil)
        let map = MIDITempoMap(bpm: 4, events: [.init(tick: 480, bpm: 240)])
        let fast = buffer.recall(now: 2, tick: nil, playhead: 480, timed: true, tempoMap: map)
        XCTAssertEqual(fast.notes.first?.first?.durationTicks, 19)
        XCTAssertEqual(fast.controls.first?.first?.tick, 490)
        let slow = buffer.recall(now: 2, tick: nil, playhead: 0, timed: true, tempoMap: map)
        XCTAssertEqual(slow.notes.first?.first?.durationTicks, 1)
    }

    func testRunningRecallKeepsUnwrappedMusicalTicksWithTempoChanges() {
        let cycle = 480..<960
        var buffer = MIDIFlashback()
        buffer.receive(.press(60, 90), now: 1, bpm: 120, tick: 990, cycle: cycle)
        buffer.receive(.control(.modulation, 42), now: 1.1, bpm: 120, tick: 1080, cycle: cycle)
        buffer.finishPlayback(at: 1200)
        let map = MIDITempoMap(bpm: 120, events: [.init(tick: 480, bpm: 60)])
        let result = buffer.recall(now: 2, tick: nil, playhead: 0, timed: true, tempoMap: map)
        XCTAssertEqual(result.notes.first?.first?.startTick, 510)
        XCTAssertEqual(result.notes.first?.first?.durationTicks, 210)
        XCTAssertEqual(result.controls.first?.first?.tick, 600)
    }
}

extension AuditionMixTests {
    func testCycleClockCountsFractionalBeatBoundaryOnlyOnce() {
        let window = PlaybackWindow(end: 1920, start: 480, cycle: 480..<528, leadInBeats: 0)
        XCTAssertEqual(window.performanceTick(atBeat: 0.5), 480 + 5 * 48)
        XCTAssertEqual(window.performanceTick(atBeat: 0.5.nextDown), 480 + 5 * 48)
        XCTAssertEqual(window.performanceTick(atBeat: 0.5.nextUp), 480 + 5 * 48)
    }

    @MainActor
    func testLiveTempoEditsPreserveCompletedPassesAndCyclePhase() async throws {
        let cycle = 480..<960
        var song = MIDIComposition(bpm: 240, bars: 2, notes: [
            MIDINote(pitch: 69, startTick: 480, durationTicks: 480)
        ])
        song.tempoEvents = [.init(tick: 720, bpm: 120)]
        song.outputVolume = 0
        let transport = MIDITransport()
        defer { transport.stop() }
        try transport.play(song, cycle: cycle, metronome: true)

        func readClock() throws -> Int {
            let elapsed = try XCTUnwrap(transport.performanceTick(bpm: song.bpm))
            let wrapped = transport.tick(bpm: song.bpm)
            XCTAssertTrue(cycle.contains(wrapped))
            let expected = cycle.lowerBound + (elapsed - cycle.lowerBound) % cycle.count
            let difference = abs(wrapped - expected)
            XCTAssertLessThan(min(difference, cycle.count - difference), 48)
            return elapsed
        }

        var completed = 0
        for tempo in [180, 100] {
            // Wait for a phase away from the wrap so a restart at the cycle start
            // cannot pass as a successful resume. The first two passes take 0.75 s.
            let deadline = ProcessInfo.processInfo.systemUptime + 3
            var before = try readClock()
            while (before - cycle.lowerBound) / cycle.count < completed + 2 ||
                    !(160...260).contains((before - cycle.lowerBound) % cycle.count) {
                guard ProcessInfo.processInfo.systemUptime < deadline else {
                    return XCTFail("Playback did not advance through two more cycles")
                }
                try await Task.sleep(for: .milliseconds(12))
                transport.update()
                let next = try readClock()
                XCTAssertGreaterThanOrEqual(next, before)
                before = next
            }
            completed = (before - cycle.lowerBound) / cycle.count
            let old = song
            song.tempoEvents = [.init(tick: 720, bpm: tempo)]
            try transport.synchronize(from: old, to: song)
            XCTAssertTrue(transport.isPlaying)
            let resumed = try readClock()
            XCTAssertGreaterThanOrEqual(resumed, before)
            XCTAssertLessThan(resumed - before, 100)
        }

        // Starting a new playback must not inherit the previous take's pass count.
        transport.stop()
        try transport.play(song, cycle: cycle)
        XCTAssertTrue(cycle.contains(try readClock()))
    }
}

extension AuditionMixTests {
    private func rampSong() -> MIDIComposition {
        var song = MIDIComposition(bpm: 120, bars: 1, notes: [
            MIDINote(pitch: 62, startTick: 150, durationTicks: 300)
        ])
        song.tempoEvents = [.init(tick: 480, bpm: 240, curve: MIDITempoCurve(bend: 1, division: 16))]
        return song
    }

    func testCurvedProjectRequiresVersionTwelveAndStepProjectsRemainCompatible() throws {
        var song = rampSong()
        let data = try MIDIProject(song).data()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 12)
        XCTAssertEqual(try MIDIProject.read(data).composition, song)
        object["version"] = 11
        XCTAssertThrowsError(try MIDIProject.read(JSONSerialization.data(withJSONObject: object)))

        // A straight ramp still requires the new reader, even when its bend is zero.
        song.tempoEvents = [.init(tick: 480, bpm: 240, curve: MIDITempoCurve())]
        let linear = try MIDIProject(song).data()
        let header = try XCTUnwrap(JSONSerialization.jsonObject(with: linear) as? [String: Any])
        XCTAssertEqual(header["version"] as? Int, 12)
        XCTAssertEqual(try MIDIProject.read(linear).composition, song)

        song.tempoEvents = [.init(tick: 480, bpm: 240)]
        let steps = try MIDIProject(song).data()
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: steps) as? [String: Any])
        XCTAssertEqual(old["version"] as? Int, 11)
        XCTAssertFalse(String(decoding: steps, as: UTF8.self).contains("\"curve\""))
        XCTAssertEqual(try MIDIProject.read(steps).composition, song)
        old["version"] = 12
        XCTAssertThrowsError(try MIDIProject.read(JSONSerialization.data(withJSONObject: old)))
    }

    func testProjectRejectsCorruptCurveParametersBeforeExpansion() throws {
        let data = try MIDIProject(rampSong()).data()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var composition = try XCTUnwrap(object["composition"] as? [String: Any])
        var points = try XCTUnwrap(composition["tempoEvents"] as? [[String: Any]])
        for (bend, division) in [(1.01, 16), (-1.01, 16), (0.5, 0), (0.5, -1)] {
            points[0]["curve"] = ["bend": bend, "division": division] as [String: Any]
            composition["tempoEvents"] = points
            object["composition"] = composition
            XCTAssertThrowsError(try MIDIProject.read(JSONSerialization.data(withJSONObject: object)))
        }
    }

    func testRampConductorBytesAndImportedTimingMatchLeftEdgeSteps() throws {
        let song = rampSong()
        let data = song.midiData()
        // The four left-edge rates are 120, 172.5, 210 and 232.5 BPM.
        let conductor = Data([
            0, 0xff, 0x51, 3, 0x07, 0xa1, 0x20,
            0, 0xff, 0x58, 4, 4, 2, 24, 8,
            120, 0xff, 0x51, 3, 0x05, 0x4e, 0xb2,
            120, 0xff, 0x51, 3, 0x04, 0x5c, 0x12,
            120, 0xff, 0x51, 3, 0x03, 0xf0, 0x11,
            120, 0xff, 0x51, 3, 0x03, 0xd0, 0x90,
            0, 0xff, 0x2f, 0
        ])
        XCTAssertEqual(data.dropFirst(22).prefix(conductor.count), conductor)
        let imported = try MIDIComposition.readMIDI(data)
        XCTAssertEqual(imported.tempoEvents.map(\.tick), [120, 240, 360, 480])
        XCTAssertEqual(imported.tempoEvents.map(\.microseconds), [347826, 285714, 258065, 250000])
        XCTAssertTrue(imported.tempoEvents.allSatisfy { $0.curve == nil })
        for tick in [0, 119, 120, 239, 240, 360, 479, 480, 720] {
            XCTAssertEqual(imported.tempoMap.microseconds(at: tick), song.tempoMap.microseconds(at: tick))
        }
        XCTAssertEqual(imported.duration, song.duration, accuracy: 0.000001)
    }

    func testRampSelectionChasesInteriorTempoAndKeepsOriginalStepPhase() throws {
        var song = rampSong()
        let block = MIDIRegion(startTick: 150, durationTicks: 300)
        song.current.regionLayout = [block]
        let key = RegionKey(track: song.current.id, region: block.id)
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: [key]))
        let selected = try XCTUnwrap(RollNotes(song, ids: [song.notes[0].id]))
        let selections = [song.excerpt(in: block.ticks), selected.excerpt(in: song), group.excerpt(in: song)]
        for selection in selections {
            let excerpt = try XCTUnwrap(selection)
            let imported = try MIDIComposition.readMIDI(excerpt.midiData(endTick: block.durationTicks))
            for result in [excerpt, imported] {
                XCTAssertEqual(result.tempoEvents.map(\.tick), [0, 90, 210])
                XCTAssertEqual(result.tempoEvents.map(\.microseconds), [347826, 285714, 258065])
                XCTAssertTrue(result.tempoEvents.allSatisfy { $0.curve == nil })
                XCTAssertEqual(result.tempoMap.seconds(at: 300),
                               song.tempoMap.seconds(at: 450) - song.tempoMap.seconds(at: 150), accuracy: 0.000001)
                XCTAssertEqual(result.notes.first?.startTick, 0)
                XCTAssertEqual(result.notes.first?.durationTicks, 300)
            }
        }
    }

    func testRampSequencerAndStemUseSameClockThroughCycleAndCut() throws {
        var song = rampSong()
        let stem = try AudioStem.read(wav(sample: 0.125), at: 120)
        try song.addStems([stem])
        let cycle = 120..<720
        let (engine, sequence, _) = try MIDITransport.makeGraph(song, cycle: cycle)
        defer { engine.stop() }
        let track = try XCTUnwrap(sequence.tracks.first)
        let click = try MIDITransport.addClick(to: sequence, engine: engine, range: cycle,
                                               loop: true, countIn: 0, song: song)
        // The ramp reaches tick 480 at 0.34790125 seconds. The cycle begins at 0.125 s.
        let rampEnd = 0.34790125 - 0.125
        XCTAssertEqual(track.loopRange.length, (rampEnd + 0.125) * 2, accuracy: 0.000002)
        XCTAssertEqual(click.loopRange.length, track.loopRange.length, accuracy: 0.000002)
        var starts = [Double]()
        var lengths = [Double]()
        track.enumerateEvents(in: AVMakeBeatRange(0, 2)) { event, time, _ in
            guard let note = event as? AVMIDINoteEvent else { return }
            starts.append(time.pointee)
            lengths.append(note.duration)
        }
        XCTAssertEqual(try XCTUnwrap(starts.first), 0.347826 / 8, accuracy: 0.000002)
        let expectedDuration = (90 * 0.347826 + 120 * 0.285714 + 90 * 0.258065) / 480
        XCTAssertEqual(try XCTUnwrap(lengths.first), expectedDuration * 2, accuracy: 0.000002)
        let seek = try XCTUnwrap(StemPlayer.attach(to: AVAudioEngine(), song: song, origin: 480).first)
        XCTAssertEqual(seek.offset, 10_699)
        XCTAssertEqual(seek.count, 13_301)
        try song.editAudio(stem.regions[0].id, .split(480))
        XCTAssertEqual(song.stems[0].regions.map(\.firstFrame), [0, 10_699])
        XCTAssertEqual(song.stems[0].playbackRegions(tempoMap: song.tempoMap), stem.regions)
        let loop = try XCTUnwrap(StemPlayer.attach(to: AVAudioEngine(), song: song, cycle: cycle).first)
        XCTAssertEqual(loop.count, 16_699)
    }

    func testRampWAVPlacesMIDIAndUnwarpedStemAtSameBeat() throws {
        var song = rampSong()
        song.notes[0].startTick = 480
        try song.addStems([AudioStem.read(wav(sample: 0.125), at: 480)])
        var restored = try MIDIProject.read(MIDIProject(song).data()).composition
        for stemOnly in [false, true] {
            restored.stems[0].muted = !stemOnly
            restored.current.muted = stemOnly
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
            defer { try? FileManager.default.removeItem(at: url) }
            try MIDITransport.renderWAV(restored, to: url)
            let file = try AVAudioFile(forReading: url)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)))
            try file.read(into: buffer)
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            let frames = 0..<Int(buffer.frameLength)
            let first = try XCTUnwrap(frames.first { abs(samples[$0]) > 0.001 })
            XCTAssertEqual(Double(first) / 44_100, 0.34790125, accuracy: stemOnly ? 0.002 : 0.035)
            XCTAssertEqual(Double(file.length) / 44_100, 2.09790125, accuracy: 0.00005)
            if stemOnly {
                let last = try XCTUnwrap(frames.last { abs(samples[$0]) > 0.001 })
                XCTAssertEqual(last - first + 1, 22_050, accuracy: 128)
            }
        }
    }
}

extension ArrangementMeterTests {
    // 4/4, then a shortened 3/4 bar, then 5/8 from tick 3000 onwards.
    private var changingMeter: MIDIMeter {
        MIDIMeter(4, 4, changes: [.init(tick: 1920, meter: MIDIMeter(3, 4)),
                                  .init(tick: 3000, meter: MIDIMeter(5, 8))])
    }

    func testVariableBarsDriveRegionCreationResizeSplitAndLoopBounds() throws {
        var song = MIDIComposition(bars: 4, meter: changingMeter)
        let id = try XCTUnwrap(song.current.createRegion(1..<3, limit: 4))
        XCTAssertEqual(song.current.regions.first?.ticks, 1920..<4200)
        XCTAssertEqual(song.current.regions.first?.range(in: changingMeter), 1..<3)
        song.current.resizeRegion(id, bars: 1, limit: 4)
        XCTAssertEqual(song.current.regions.first?.ticks, 1920..<3000)
        song.notes = [MIDINote(pitch: 63, startTick: 1920, durationTicks: 300)]
        XCTAssertTrue(song.current.setLoop(id, until: 9000, limit: 4))
        XCTAssertEqual(song.current.regions.first?.endTick, 5400)
        XCTAssertEqual(song.current.playbackNotes.map(\.startTick), [1920, 3000, 4080, 5160])
        XCTAssertNotNil(song.current.splitRegion(at: 2))
        XCTAssertEqual(song.current.regions.map(\.ticks), [1920..<3000, 3000..<5400])
        XCTAssertEqual(song.current.playbackNotes.last?.durationTicks, 240)
    }

    func testRegionAndLayerExportsRebaseMeterAndClipLastShortBar() throws {
        let note = MIDINote(pitch: 64, startTick: 2100, durationTicks: 2100)
        var song = MIDIComposition(bars: 4, notes: [note], meter: changingMeter)
        let block = MIDIRegion(startTick: 2100, durationTicks: 2100)
        song.current.regionLayout = [block]
        let key = RegionKey(track: song.current.id, region: block.id)
        let group = try XCTUnwrap(MIDIRegionGroup(song, selection: [key]))
        let notes = try XCTUnwrap(RollNotes(song, ids: [note.id]))
        for selection in [group.excerpt(in: song), notes.excerpt(in: song)] {
            let excerpt = try XCTUnwrap(selection)
            XCTAssertEqual(excerpt.meter, MIDIMeter(3, 4, changes: [.init(tick: 900, meter: MIDIMeter(5, 8))]))
            XCTAssertEqual(excerpt.current.meter, excerpt.meter)
            XCTAssertEqual(excerpt.bars, 2)
            XCTAssertEqual(excerpt.endTick, 2100)
        }
        XCTAssertNotNil(notes.paste(into: &song, at: 4200))
        XCTAssertEqual(song.bars, 5)
    }
}

extension ArrangementMeterTests {
    func testBrushAndQuantizationResetAtShortenedDownbeatInEitherDirection() throws {
        let timing = TimeQuantizer(step: 480)
        XCTAssertEqual(timing.nearest(2980, within: 0...5399, meter: changingMeter), 3000)
        XCTAssertEqual(timing.nearest(3010, within: 0...5399, meter: changingMeter), 3000)
        for reverse in [false, true] {
            var song = MIDIComposition(bars: 4, meter: changingMeter)
            var brush = try XCTUnwrap(MIDIBrush(song, scope: .track, tick: reverse ? 3500 : 1440,
                                               pitch: 60, timing: timing, scale: nil, pattern: nil))
            let painted = brush.paint(&song, tick: reverse ? 1440 : 3500, pitch: 60, shift: false)
            let ordered = painted.sorted { $0.startTick < $1.startTick }
            XCTAssertEqual(ordered.map(\.startTick), [1440, 1920, 2400, 2880, 3000, 3480])
            XCTAssertEqual(ordered.map(\.durationTicks), [480, 480, 480, 120, 480, 480])
        }
    }

    func testStepTiePasteAndFlashbackUseChangingMeterProjectLimit() throws {
        var song = MIDIComposition(bars: 3, meter: changingMeter)
        let ids = try XCTUnwrap(song.insertStep([60: 84], at: 4080, length: 120))
        XCTAssertEqual(song.bars, 4)
        XCTAssertNotNil(song.tieStep(at: 4200, length: 240, previousIDs: ids))
        let phrase = try XCTUnwrap(MIDIPhrase(song.current, ids: ids, time: nil))
        let end = changingMeter.tick(atBar: 1024)
        XCTAssertNil(song.paste(phrase, at: end - 359))
        XCTAssertNil(song.insertStep([65: 64], at: end - 119, length: 120))
        XCTAssertNil(song.insertFlashback([[MIDINote(pitch: 72, startTick: end - 59, durationTicks: 60)]]))
        XCTAssertNotNil(song.paste(phrase, at: end - 360))
        XCTAssertEqual(song.bars, 1024)
    }
}

extension ArrangementMeterTests {
    func testMinimumBarsIncludeLastMeterEventAndAudioEndsOnRealBarLine() throws {
        var song = MIDIComposition(bpm: 120, bars: 3, meter: changingMeter)
        XCTAssertEqual(song.requiredBars(at: 120), 3)
        let clip = AudioRegion(startTick: 3000, firstFrame: 0, endFrame: 60_000)
        let stem = AudioStem(name: "Test", bookmark: Data([1]), scoped: false, rate: 48_000,
                             frames: 60_000, peaks: Data([0]), regions: [clip])
        XCTAssertTrue(stem.isValid(bpm: 120, bars: 3, meter: changingMeter))
        XCTAssertFalse(stem.isValid(bpm: 121, bars: 3, meter: changingMeter))
        XCTAssertEqual(clip.edited(.move, by: 800, scale: 50, frames: 60_000, bars: 3,
                                   minimum: 120, meter: changingMeter), clip)
        try song.addStems([stem])
        XCTAssertEqual(song.requiredBars(at: 121), 4)
        try song.editAudio(clip.id, .duplicate)
        XCTAssertEqual(song.bars, 4)
        XCTAssertEqual(song.stems[0].regions.last?.startTick, 4200)
    }
}

extension ArrangementMeterTests {
    func testStepLongerThanEntireShortenedTimelineIsRejected() {
        let changes = (1...1023).map { MIDIMeterChange(tick: $0, meter: MIDIMeter(1, 16)) }
        var song = MIDIComposition(bars: 1024, meter: MIDIMeter(4, 4, changes: changes))
        XCTAssertEqual(song.endTick, 1143)
        XCTAssertNil(song.insertStep([60: 100], at: 0, length: 1920))
        XCTAssertNil(song.tieStep(at: 1, length: 1920))
        XCTAssertTrue(song.notes.isEmpty)
    }

    func testBarLengthChordProgressionTracksShortenedAndChangingBars() throws {
        var song = MIDIComposition(bars: 3, meter: changingMeter)
        let chords = try XCTUnwrap(ChordBlock.progression("C F G", startingAt: 1920, length: 1080,
                                                          meter: changingMeter, barsPerChord: 1))
        XCTAssertEqual(chords.map(\.ticks), [1920..<3000, 3000..<4200, 4200..<5400])
        XCTAssertTrue(song.writeChords(chords))
        XCTAssertEqual(song.bars, 4)
        song.addAccompaniment(.pulse)
        XCTAssertEqual(song.current.regions.first?.ticks, 1920..<5400)
        XCTAssertEqual(song.current.meter, changingMeter)
        XCTAssertNil(ChordBlock.progression("C F", startingAt: changingMeter.tick(atBar: 1023),
                                            length: 1200, meter: changingMeter, barsPerChord: 1))
    }
}

final class MIDIMarkerTests: XCTestCase {
    @MainActor
    func testMarkerOnlyChangesAreDetectedInDraftsAndSavedProjects() throws {
        let session = MIDIProjectSession()
        var song = MIDIComposition()
        XCTAssertFalse(session.hasChanges(song))
        song.setMarker("Intro", at: 0)
        XCTAssertTrue(session.hasChanges(song))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try session.write(song, to: file, replacing: true)
        XCTAssertFalse(session.hasChanges(song))
        song.setMarker("Opening", at: 0)
        XCTAssertTrue(session.hasChanges(song))
        song.setMarker("Intro", at: 0)
        XCTAssertFalse(session.hasChanges(song))
        song.moveMarker(from: 0, to: 120)
        XCTAssertTrue(session.hasChanges(song))
        song.setMarker(nil, at: 120)
        XCTAssertTrue(session.hasChanges(song))
        session.reset()
        XCTAssertFalse(session.hasChanges(song))
    }

    func testMarkerNavigationDistinguishesSeekingFromCycling() {
        var song = MIDIComposition(bars: 1, meter: MIDIMeter(5, 8))
        for offset in [-1, 0, 1] {
            XCTAssertNil(song.markerTarget(offset, at: 0, looping: false))
        }
        song.setMarker("A", at: 120)
        song.setMarker("B", at: 480)
        song.setMarker("C", at: 960)
        for looping in [false, true] {
            XCTAssertNil(song.markerTarget(-1, at: 0, looping: looping))
            XCTAssertNil(song.markerTarget(0, at: 119, looping: looping))
            XCTAssertEqual(song.markerTarget(1, at: 119, looping: looping), 120)
            XCTAssertNil(song.markerTarget(-1, at: 120, looping: looping))
            XCTAssertEqual(song.markerTarget(-1, at: 480, looping: looping), 120)
            XCTAssertEqual(song.markerTarget(0, at: 481, looping: looping), 480)
            XCTAssertEqual(song.markerTarget(1, at: 481, looping: looping), 960)
            XCTAssertNil(song.markerTarget(1, at: song.endTick - 1, looping: looping))
        }
        XCTAssertEqual(song.markerTarget(-1, at: 481, looping: false), 480)
        XCTAssertEqual(song.markerTarget(-1, at: 481, looping: true), 120)
        XCTAssertNil(song.markerTarget(-1, at: 121, looping: true))
    }

    func testEditingMaintainsOrderedUniqueMarkersAndHalfOpenRanges() {
        var song = MIDIComposition(bars: 2, meter: MIDIMeter(3, 4))
        XCTAssertTrue(song.setMarker("", at: 1440))
        XCTAssertTrue(song.setMarker(" Intro ", at: 120))
        XCTAssertEqual(song.markers[1].title(index: 1), "Marker 2")
        XCTAssertEqual(song.markers[0].title(index: 0), "Intro")
        XCTAssertTrue(song.setMarker("Verse", at: 1440))
        XCTAssertNil(song.markerRange(at: 119))
        XCTAssertEqual(song.markerRange(at: 120), 120..<1440)
        XCTAssertEqual(song.markerRange(at: 1439), 120..<1440)
        XCTAssertEqual(song.markerRange(at: 1440), 1440..<2880)
        XCTAssertNil(song.markerRange(at: 2880))
        XCTAssertTrue(song.moveMarker(from: 120, to: 1920))
        XCTAssertTrue(song.moveMarker(from: 1920, to: 480, copy: true))
        XCTAssertTrue(song.moveMarker(from: 1920, to: 960))
        XCTAssertEqual(song.markers.map(\.tick), [480, 960, 1440])
        let before = song
        XCTAssertFalse(song.moveMarker(from: 480, to: 960))
        XCTAssertFalse(song.moveMarker(from: 960, to: 1440, copy: true))
        XCTAssertFalse(song.moveMarker(from: 1, to: 2))
        XCTAssertFalse(song.moveMarker(from: 960, to: song.endTick))
        XCTAssertFalse(song.setMarker("Invalid", at: -1))
        XCTAssertFalse(song.setMarker(nil, at: 0))
        XCTAssertEqual(song, before)
        XCTAssertEqual(song.markers(in: 600..<1440), [.init(tick: 360, name: "Intro")])
        XCTAssertEqual(song.markers(in: 1440..<1441), [.init(tick: 0, name: "Verse")])
        XCTAssertTrue(song.markers(in: 600..<900).isEmpty)
        XCTAssertTrue(song.setMarker(nil, at: 960))
        XCTAssertEqual(song.markerRange(at: 960), 480..<1440)
    }

    func testNamesAreSingleLineAndPreserveWholeCharactersAtByteLimit() {
        XCTAssertEqual(MIDIMarker.clean(" \t도입\n후렴\u{0} "), "도입 후렴")
        let korean = String(repeating: "가", count: 85)
        XCTAssertEqual(MIDIMarker.clean(korean + "나"), korean)
        let prefix = String(repeating: "a", count: 249)
        XCTAssertEqual(MIDIMarker.clean(prefix + " 👨‍👩‍👧"), prefix)
        XCTAssertEqual(MIDIMarker.clean(" 👨‍👩‍👧 "), "👨‍👩‍👧")
    }

    func testMarkedProjectsRequireVersionFourteenAndOlderFilesNeedNoMarkerField() throws {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 1920, meter: MIDIMeter(5, 8))])
        var song = MIDIComposition(bars: 2, meter: meter)
        song.setMarker("후렴", at: 1920)
        song.setMarker("", at: 0)
        let data = try MIDIProject(song).data()
        XCTAssertEqual(try MIDIProject.read(data).composition, song)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 14)
        object["version"] = 13
        XCTAssertThrowsError(try MIDIProject.read(JSONSerialization.data(withJSONObject: object)))
        var old = try XCTUnwrap(object["composition"] as? [String: Any])
        old.removeValue(forKey: "markers")
        object["composition"] = old
        song.markers = []
        let legacy = try MIDIProject.read(JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(legacy, MIDIProject(song))
        XCTAssertEqual(try MIDIProject.read(legacy.data()), legacy)
    }

    func testMarkerValidationRejectsMalformedInputOnBothSaveAndLoad() throws {
        var song = MIDIComposition(bars: 1)
        let marker = MIDIMarker(tick: 100, name: "A")
        let invalid: [[MIDIMarker]] = [
            [marker, marker], [marker, .init(tick: 99, name: "B")],
            [.init(tick: -1, name: "")], [.init(tick: song.endTick, name: "")],
            [.init(tick: 0, name: " leading")], [.init(tick: 0, name: "A\u{7}B")],
            [.init(tick: 0, name: String(repeating: "한", count: 86))]
        ]
        for markers in invalid {
            song.markers = markers
            let project = MIDIProject(song)
            XCTAssertThrowsError(try project.data())
            let unchecked = try JSONEncoder().encode(project)
            XCTAssertThrowsError(try MIDIProject.read(unchecked))
        }
    }
}
