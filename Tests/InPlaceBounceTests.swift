import AVFoundation
import XCTest
@testable import Resona

final class InPlaceBounceTests: XCTestCase {
    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("Keys.wav")
    }

    func testSelectionClipsHeldNoteToExactGridAndPreservesSource() async throws {
        let destination = try scratch()
        var song = MIDIComposition(bpm: 123, bars: 2, notes: [
            .init(pitch: 60, startTick: 0, durationTicks: 1680)
        ])
        song.tempoEvents = [.init(tick: 480, bpm: 90)]
        song.outputVolume = 0
        song.current.pan = -0.35
        song.current.volume = 0.7
        song.tracks.append(MIDITrack(notes: [.init(pitch: 44, startTick: 240)]))
        song.active = 1
        let selection = 157..<996
        let request = InPlaceBounce(song: song, index: 0, range: selection, muteSource: true)
        let source = try request.source()
        XCTAssertEqual(source.tracks.count, 1)
        XCTAssertEqual(source.active, 0)
        XCTAssertEqual(source.current.pan, -0.35)
        XCTAssertEqual(source.current.volume, 0.7)
        XCTAssertEqual(source.outputVolume, 1)
        XCTAssertNil(source.outputEQ)
        let result = try await request.write(to: destination)
        XCTAssertEqual(result.tracks, song.tracks)
        XCTAssertEqual(result.active, 1)
        XCTAssertEqual(result.outputVolume, 0)
        XCTAssertEqual(result.bars, song.bars)
        let audio = try XCTUnwrap(result.stems.first)
        XCTAssertEqual(audio.pan, 0)
        XCTAssertEqual(audio.volume, 1)
        XCTAssertNil(audio.equalizer)
        XCTAssertTrue(audio.peaks.contains { $0 != 0 })
        let region = try XCTUnwrap(audio.regions.first)
        let grid = AudioFrameGrid(rate: 44_100, tempoMap: song.tempoMap)
        XCTAssertEqual(region.startTick, selection.lowerBound)
        XCTAssertEqual(region.duration(grid), selection.count)
        XCTAssertEqual(audio.frames, grid.frame(at: selection.upperBound) - grid.frame(at: selection.lowerBound))
        let restored = try MIDIProject.read(MIDIProject(result).data()).composition
        let file = try XCTUnwrap(restored.stems.first).open()
        XCTAssertEqual(file.length, audio.frames)
        XCTAssertEqual(file.fileFormat.commonFormat, .pcmFormatFloat32)
        XCTAssertEqual(file.fileFormat.channelCount, 2)
    }

    func testFullTrackMovesSoloToBounceAndKeepsInstrumentEditable() async throws {
        let destination = try scratch()
        var song = MIDIComposition(bars: 1, notes: [.init(pitch: 67, startTick: 240)])
        song.current.solo = true
        let result = try await InPlaceBounce(song: song, index: 0, range: nil, muteSource: true)
            .write(to: destination)
        XCTAssertTrue(result.current.muted)
        XCTAssertFalse(result.current.solo)
        XCTAssertTrue(result.stems.first?.solo == true)
        XCTAssertEqual(result.notes, song.notes)
        XCTAssertEqual(result.stems.first?.frames, 88_200)
        XCTAssertEqual(result.stems.first?.regions.first?.startTick, 0)
        XCTAssertEqual(result.endTick, song.endTick)
        XCTAssertTrue(result.hasAudibleContent)
    }

    func testNoOverwriteEmptyRangesOrWritesAfterCancellation() async throws {
        let destination = try scratch()
        let song = MIDIComposition(bars: 1, notes: [.init(pitch: 60, startTick: 720)])
        let request = InPlaceBounce(song: song, index: 0, range: nil, muteSource: false)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await request.write(to: destination)
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled render succeeded")
        } catch is CancellationError {}
        for range in [0..<480, 0..<0, -5..<721, 0..<1921] {
            let invalid = InPlaceBounce(song: song, index: 0, range: range, muteSource: false)
            XCTAssertThrowsError(try invalid.source())
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let previous = Data([1, 2, 3])
        try previous.write(to: destination)
        do {
            _ = try await request.write(to: destination)
            XCTFail("Existing WAV overwritten")
        } catch InPlaceBounce.Failure.exists {}
        XCTAssertEqual(try Data(contentsOf: destination), previous)
    }
}
