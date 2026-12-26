import AVFoundation
import XCTest
@testable import Resona

final class TrackExportTests: XCTestCase {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func stem(_ folder: URL) throws -> AudioStem {
        let file = folder.appendingPathComponent("Voice.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let audio = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
        audio.frameLength = audio.frameCapacity
        let samples = try XCTUnwrap(audio.floatChannelData)[0]
        for frame in 0..<44100 { samples[frame] = Float(sin(Double(frame) / 20)) * 0.2 }
        try autoreleasepool {
            let output = try AVAudioFile(forWriting: file, settings: format.settings)
            try output.write(from: audio)
        }
        return try AudioStem.read(file, at: 0)
    }

    func testNamesTrackNumbersAndMixerIsolationAreStable() throws {
        let directory = try scratch()
        var song = MIDIComposition(bars: 1, notes: [.init(pitch: 60, startTick: 0)])
        song.outputVolume = 0.4
        song.current.rename(" .. /Voice:\n")
        song.current.muted = true
        song.current.pan = 0.5
        song.tracks.append(MIDITrack())
        song.stems = [try stem(directory)]
        song.stems[0].solo = true
        let batch = TrackExport(song: song, title: String(repeating: "가", count: 128))
        XCTAssertLessThan(batch.folder.utf8.count, 220)
        XCTAssertEqual(batch.lanes.map(\.filename), ["01 Voice.wav", "03 Voice.wav"])
        XCTAssertEqual(batch.lanes.map(\.audible), [false, true])
        let solo = batch.isolated(try XCTUnwrap(batch.lanes.first), includeOutput: false)
        XCTAssertTrue(solo.stems.isEmpty)
        XCTAssertFalse(solo.current.muted)
        XCTAssertEqual(solo.current.pan, 0.5)
        XCTAssertEqual(solo.outputVolume, 1)
        let audio = batch.isolated(try XCTUnwrap(batch.lanes.last), includeOutput: true)
        XCTAssertEqual(audio.outputVolume, 0.4)
        XCTAssertFalse(audio.soloing)
        XCTAssertTrue(audio.current.notes.isEmpty)
        XCTAssertEqual(batch.song, song)
    }

    func testSelectionRendersAlignedAudioAndMIDIWithoutOverwritingExistingFolder() async throws {
        let directory = try scratch()
        var song = MIDIComposition(bars: 1, notes: [.init(pitch: 60, startTick: 0, durationTicks: 960)])
        song.stems = [try stem(directory)]
        let batch = TrackExport(song: song, title: "Song")
        let previous = directory.appendingPathComponent(batch.folder)
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: false)
        let sentinel = previous.appendingPathComponent("save.txt")
        try Data([12]).write(to: sentinel)
        let output = try await batch.write(to: directory, options: .init(selected: [0, 1], range: 120..<600)) { _, _ in }
        XCTAssertEqual(output.lastPathComponent, "Song - Tracks 2")
        XCTAssertEqual(try Data(contentsOf: sentinel), Data([12]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path).count, 2)
        for lane in batch.lanes {
            let url = output.appendingPathComponent(lane.filename)
            let info = try WavInfo(url: url)
            XCTAssertEqual(info.sampleCount, 22050)
            XCTAssertEqual(info.bitsPerSample, 24)
            let waveform = try await MasterWaveformData.load(url: url)
            XCTAssertGreaterThan(waveform.peak, 0.0001)
        }
    }

    func testCancellationAfterFirstFileRemovesTheStagedBatch() async throws {
        let directory = try scratch()
        var song = MIDIComposition(bars: 1, notes: [.init(pitch: 60, startTick: 0)])
        song.tracks.append(MIDITrack(notes: [.init(pitch: 62, startTick: 240)]))
        let batch = TrackExport(song: song, title: "Mix")
        let job = Task {
            try await batch.write(to: directory, options: .init(selected: [0, 1])) { index, _ in
                if index == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await job.value
            XCTFail("Cancelled batch succeeded")
        } catch is CancellationError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }
}

extension TrackExportTests {
    func testSeparateMIDIClipsKeepTimingChannelsAndMetadata() async throws {
        let directory = try scratch()
        var song = MIDIComposition(bars: 2, notes: [.init(pitch: 60, startTick: 0, durationTicks: 840)],
                                   meter: MIDIMeter(3, 4))
        song.tempoEvents = [.init(tick: 720, bpm: 90)]
        song.setKey(.init(fifths: 2, minor: false), at: 0)
        song.markers = [.init(tick: 960, name: "후렴")]
        song.current.rename("Keys")
        song.current.sourceChannel = 3
        song.current.controls = [.init(tick: 120, kind: .modulation, value: 45)]
        var drums = MIDITrack(notes: [.init(pitch: 36, startTick: 1200, durationTicks: 480)])
        drums.drums = true
        drums.rename("Kit")
        song.tracks.append(drums)
        song.tracks.append(MIDITrack(notes: [.init(pitch: 52, startTick: 1440)]))
        var automation = MIDITrack()
        automation.rename("Control")
        automation.sourceChannel = 7
        automation.controls = [.init(tick: 840, kind: .bend, value: 1900)]
        song.tracks.append(automation)
        song.stems = [try stem(directory)]

        let batch = TrackExport(song: song, title: "Song", format: .midi)
        let range = 480..<1440
        XCTAssertEqual(batch.lanes.count, 4)
        let lanes = batch.available(in: range)
        XCTAssertEqual(lanes.map(\.filename), ["01 Keys.mid", "02 Kit.mid", "04 Control.mid"])
        let output = try await batch.write(to: directory, options: .init(selected: [0, 1, 2, 3], range: range)) { _, _ in }
        XCTAssertEqual(output.lastPathComponent, "Song - MIDI Tracks")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path).count, 3)
        for lane in lanes {
            let data = try Data(contentsOf: output.appendingPathComponent(lane.filename))
            let decoded = try MIDIComposition.readMIDI(data)
            XCTAssertEqual(decoded.tracks.count, 1)
            XCTAssertEqual(decoded.current.title, lane.name)
            XCTAssertEqual(decoded.tempoMap.bpm(at: 240), 90)
            XCTAssertEqual(decoded.markers, [.init(tick: 480, name: "후렴")])
            XCTAssertEqual(decoded.keyChanges, song.keyChanges)
            XCTAssertEqual(decoded.meter, song.meter)
            let sequencer = AVAudioSequencer(audioEngine: AVAudioEngine())
            try sequencer.load(from: data, options: [])
            XCTAssertEqual(try XCTUnwrap(sequencer.tracks.last).lengthInBeats, 2, accuracy: 0.01)
            switch lane.id {
            case 0:
                XCTAssertEqual(decoded.current.sourceChannel, 3)
                XCTAssertEqual(decoded.current.controls, [.init(tick: 0, kind: .modulation, value: 45)])
                XCTAssertEqual(decoded.notes.first?.startTick, 0)
                XCTAssertEqual(decoded.notes.first?.durationTicks, 360)
            case 1:
                XCTAssertTrue(decoded.current.drums)
                XCTAssertEqual(decoded.notes.first?.startTick, 720)
                XCTAssertEqual(decoded.notes.first?.durationTicks, 240)
            case 3:
                XCTAssertTrue(decoded.notes.isEmpty)
                XCTAssertEqual(decoded.current.controls, [.init(tick: 360, kind: .bend, value: 1900)])
            default: XCTFail("Unexpected lane")
            }
        }
    }

    func testMIDIExportWholeTrackSubsetAndEmptyRange() async throws {
        let directory = try scratch()
        var song = MIDIComposition(bars: 2, notes: [.init(pitch: 60, startTick: 0, durationTicks: 480)])
        var track = MIDITrack(notes: [.init(pitch: 67, startTick: 0, durationTicks: 480)])
        track.muted = true
        track.controls = [.init(tick: 0, kind: .modulation, value: 100)]
        song.tracks.append(track)
        let batch = TrackExport(song: song, title: "Track", format: .midi)
        let output = try await batch.write(to: directory, options: .init(selected: [1])) { _, _ in }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [batch.lanes[1].filename])
        let data = try Data(contentsOf: output.appendingPathComponent(batch.lanes[1].filename))
        let decoded = try MIDIComposition.readMIDI(data)
        XCTAssertEqual(decoded.notes.first?.pitch, 67)
        XCTAssertEqual(decoded.bars, 2)
        XCTAssertTrue(batch.available(in: 480..<960).isEmpty)
        do {
            _ = try await batch.write(to: directory, options: .init(selected: [1], range: 480..<960)) { _, _ in }
            XCTFail("A carried controller state without any events was exported")
        } catch {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [batch.folder])
        }
    }
}
