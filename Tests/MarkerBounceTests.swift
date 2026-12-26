import AVFoundation
import XCTest
@testable import Resona

final class MarkerBounceTests: XCTestCase {
    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testSectionsJoinAtAbsoluteFramesAcrossTempoChanges() throws {
        var song = MIDIComposition(bpm: 137, bars: 2)
        XCTAssertTrue(song.setTempo(83, at: 922))
        song.setMarker("A", at: 213)
        song.setMarker("B", at: 921)
        song.setMarker("C", at: 2177)
        let batch = MarkerBounce(song: song, title: "Song")
        XCTAssertEqual(batch.marked, [213, 921, 2177])
        XCTAssertEqual(batch.sections.map(\.ticks), [0..<213, 213..<921, 921..<2177, 2177..<song.endTick])
        var frame: Int64 = 0
        for part in batch.sections {
            XCTAssertEqual(part.frames.lowerBound, frame)
            frame += try MIDITransport.bounceFrameCount(song, range: part.ticks, tail: false)
            XCTAssertEqual(part.frames.upperBound, frame)
        }
        XCTAssertEqual(frame, try MIDITransport.bounceFrameCount(song, range: nil, tail: false))
    }

    func testUnsafeRepeatedAndEmptyNamesHaveUniqueStableNumbers() {
        var song = MIDIComposition(bars: 1)
        XCTAssertTrue(MarkerBounce(song: song, title: "").sections.isEmpty)
        song.setMarker("../Hook: 1", at: 0)
        song.setMarker("Hook 1", at: 60)
        song.setMarker("Hook 1", at: 120)
        song.setMarker("", at: 180)
        song.setMarker(String(repeating: "가", count: 85), at: 240)
        let batch = MarkerBounce(song: song, title: "../../")
        XCTAssertEqual(batch.folder, "Project - Sections")
        XCTAssertEqual(batch.sections.prefix(4).map(\.filename),
                       ["01 Hook 1.wav", "02 Hook 1.wav", "03 Hook 1.wav", "04 Marker 4.wav"])
        XCTAssertTrue(batch.sections.allSatisfy { $0.filename.utf8.count < 255 })
    }

    func testNonadjacentCutsRetainHeldNotesAndSkipExistingFolder() async throws {
        let folder = try scratch()
        var song = MIDIComposition(bars: 1, notes: [.init(pitch: 60, startTick: 0, durationTicks: 1440)])
        song.setMarker("Verse", at: 35)
        song.setMarker("Bridge", at: 269)
        song.setMarker("Verse", at: 519)
        let batch = MarkerBounce(song: song, title: "Mix")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(batch.folder),
                                                withIntermediateDirectories: false)
        let result = try await batch.write(to: folder, selected: [35, 519]) { _, _ in }
        XCTAssertEqual(result.lastPathComponent, "Mix - Sections 2")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: result.path).sorted(),
                       ["01 Verse.wav", "03 Verse.wav"])
        for part in batch.sections where part.id == 35 || part.id == 519 {
            let url = result.appendingPathComponent(part.filename)
            let info = try WavInfo(url: url)
            XCTAssertEqual(info.sampleCount, Int64(part.frames.count))
            XCTAssertEqual(info.bitsPerSample, 24)
            let wave = try await MasterWaveformData.load(url: url)
            XCTAssertGreaterThan(wave.peak, 0.0001)
        }
    }

    func testCancellationCleansEarlierSection() async throws {
        let folder = try scratch()
        var song = MIDIComposition(bars: 1, notes: [.init(pitch: 60, startTick: 0)])
        song.setMarker("A", at: 0)
        song.setMarker("B", at: 900)
        let batch = MarkerBounce(song: song, title: "Project")
        let job = Task {
            try await batch.write(to: folder, selected: batch.marked) { index, _ in
                if index == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await job.value
            XCTFail("Cancelled export succeeded")
        } catch is CancellationError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }
}

extension MarkerBounceTests {
    func testOversizedLaterSectionFailsBeforeAnyRendering() async throws {
        let folder = try scratch()
        var song = MIDIComposition(bpm: 4, bars: 1024)
        song.setMarker("Short", at: 0)
        song.setMarker("Too long", at: 120)
        let batch = MarkerBounce(song: song, title: "Long")
        do {
            _ = try await batch.write(to: folder, selected: batch.marked) { _, _ in
                XCTFail("Rendering started before checking all WAV sizes")
            }
            XCTFail("The oversized section should fail preflight")
        } catch MIDIComposerError.bounceTooLarge {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testSizeLimitIsPerFileEvenAtLargeAbsolutePositions() throws {
        let maxFrames = (Int64(UInt32.max) - 4096) / 6
        try MIDITransport.validateWAVFrames(0..<maxFrames)
        try MIDITransport.validateWAVFrames(maxFrames..<(2 * maxFrames))
        XCTAssertThrowsError(try MIDITransport.validateWAVFrames(0..<(maxFrames + 1)))
        XCTAssertThrowsError(try MIDITransport.validateWAVFrames(0..<maxFrames, floatingPoint: true))
    }

    func testOnePassAcrossAdjacentAndSkippedSectionsPreservesExactAudioOffsets() async throws {
        let folder = try scratch()
        let source = folder.appendingPathComponent("source.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData)
        for i in 0..<44100 {
            samples[0][i] = Float(i % 101) / 256
            samples[1][i] = -samples[0][i]
        }
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: source, settings: format.settings)
            try file.write(from: buffer)
        }
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.stems = [try AudioStem.read(source, at: 0)]
        // A missing source beyond the last selected cut must not block this export.
        song.stems.append(AudioStem(name: "Unavailable", bookmark: Data([0]), scoped: false, rate: 44100,
                                    frames: 44100, peaks: Data([0]),
                                    regions: [AudioRegion(startTick: 960, firstFrame: 0, endFrame: 44100)]))
        for tick in [0, 31, 195, 514, 960] { song.setMarker("Section", at: tick) }
        let batch = MarkerBounce(song: song, title: "Continuous")
        let selected: Set<Int> = [0, 31, 514]
        let result = try await batch.write(to: folder, selected: selected) { _, _ in }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: result.path).count, selected.count)
        for part in batch.sections where selected.contains(part.id) {
            let file = try AVAudioFile(forReading: result.appendingPathComponent(part.filename))
            let read = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100))
            try file.read(into: read)
            XCTAssertEqual(Int(read.frameLength), part.frames.count)
            let channels = try XCTUnwrap(read.floatChannelData)
            for i in [0, part.frames.count / 2, part.frames.count - 1] where i < Int(read.frameLength) {
                let original = Int(part.frames.lowerBound) + i
                let expected = Float(original % 101) / 256
                XCTAssertEqual(channels[0][i], expected, accuracy: 0.00001)
                XCTAssertEqual(channels[1][i], -expected, accuracy: 0.00001)
            }
        }
    }
}
