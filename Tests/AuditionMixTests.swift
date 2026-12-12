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
