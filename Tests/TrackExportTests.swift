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
