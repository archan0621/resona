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

    func testCancellationCleansMixAndEarlierSection() async throws {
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
