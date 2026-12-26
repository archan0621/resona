import AVFoundation
import XCTest
@testable import Resona

final class AudioEnvelopeTests: XCTestCase {
    private func temporaryWAV() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func fixture(edit: ((AVAudioPCMBuffer) -> Void)? = nil) throws -> MIDIComposition {
        let url = temporaryWAV()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
        pcm.frameLength = pcm.frameCapacity
        let samples = try XCTUnwrap(pcm.floatChannelData)
        samples[0].update(repeating: 0.25, count: 44100)
        samples[1].update(repeating: -0.125, count: 44100)
        edit?(pcm)
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: pcm)
        }
        var song = MIDIComposition(bpm: 120, bars: 1)
        var stem = try AudioStem.read(url, at: 0)
        stem.regions[0].envelope = AudioEnvelope(gainDB: 6, fadeIn: 0..<11025, fadeOut: 33075..<44100)
        try song.addStems([stem])
        return song
    }

    @MainActor
    func testNormalizationScansOnlyVisibleFramesOnBothChannelsAndExcludesCurrentGain() async throws {
        let song = try fixture { pcm in
            let samples = pcm.floatChannelData!
            samples[0][999] = 1
            samples[1][20000] = -0.625
            samples[0][40000] = 1
        }
        let stem = song.stems[0]
        var part = stem.regions[0]
        part.firstFrame = 1000
        part.endFrame = 40000
        part.setFade(leading: true, frames: 1000)
        part.setFade(leading: false, frames: 1000)
        let result = try await stem.normalization(for: part, targetDB: -1)
        XCTAssertEqual(result.peakDB, 20 * log10(0.625), accuracy: 0.00001)
        XCTAssertEqual(result.resultDB, -1, accuracy: 0.00001)
        XCTAssertFalse(result.limited)
        part.envelope?.gainDB = result.gainDB
        let repeated = try await stem.normalization(for: part, targetDB: -1)
        XCTAssertEqual(repeated.gainDB, result.gainDB)
        XCTAssertEqual(stem.regions[0].envelope?.gainDB, 6)
    }

    @MainActor
    func testNormalizationMeasuresFadesAndReportsGainLimits() async throws {
        let stem = try fixture { pcm in
            let samples = pcm.floatChannelData!
            samples[0][0] = 1
            samples[1][44099] = -1
        }.stems[0]
        let part = stem.regions[0]
        let result = try await stem.normalization(for: part, targetDB: 0)
        XCTAssertEqual(result.peakDB, 20 * log10(0.25), accuracy: 0.00001)
        XCTAssertTrue(result.limited)
        XCTAssertEqual(result.gainDB, 12)
        XCTAssertLessThan(result.resultDB, 0)
        let full = AudioRegion(startTick: 0, firstFrame: 0, endFrame: stem.frames)
        let down = try await stem.normalization(for: full, targetDB: -6)
        XCTAssertEqual(down.gainDB, -6)
    }

    @MainActor
    func testNormalizationRejectsSilentSourcesInvalidTargetsAndCancellation() async throws {
        let stem = try fixture { pcm in
            for c in 0..<2 { pcm.floatChannelData![c].update(repeating: 0, count: 44100) }
        }.stems[0]
        let part = stem.regions[0]
        for value in [Double.nan, .infinity, 1, -37] {
            do {
                _ = try await stem.normalization(for: part, targetDB: value)
                XCTFail("Invalid target accepted")
            } catch AudioStem.NormalizationError.invalidTarget { }
        }
        do {
            _ = try await stem.normalization(for: part, targetDB: -1)
            XCTFail("Silent region accepted")
        } catch AudioStem.NormalizationError.silent { }
        let scan = Task { try await stem.normalization(for: part, targetDB: -1) }
        scan.cancel()
        do {
            _ = try await scan.value
            XCTFail("Cancelled scan published a value")
        } catch is CancellationError { }
    }

    @MainActor
    func testSilenceTrimDetectsBothChannelsInsideEditAndPreservesTimelineAndFades() async throws {
        let stem = try fixture { pcm in
            let samples = pcm.floatChannelData!
            for c in 0..<2 { samples[c].update(repeating: 0.0009, count: 44100) }
            samples[0][999] = 1
            samples[1][8001] = -0.001
            samples[0][36000] = 0.004
            samples[0][40000] = 1
        }.stems[0]
        var region = stem.regions[0]
        region.startTick = 123
        region.firstFrame = 1000
        region.endFrame = 40000
        let detected = try await stem.signalRange(for: region, thresholdDB: -60)
        let signal = try XCTUnwrap(detected)
        XCTAssertEqual(signal, 8001..<36001)
        let map = MIDITempoMap(bpm: 120, events: [MIDITempoPoint(tick: 180, bpm: 90)])
        let grid = AudioFrameGrid(rate: stem.rate, tempoMap: map)
        let result = region.trimmingSilence(around: signal, padding: 441, grid: grid)
        XCTAssertEqual(result.id, region.id)
        XCTAssertEqual(result.envelope, region.envelope)
        XCTAssertGreaterThan(result.startTick, 180)
        XCTAssertLessThanOrEqual(result.firstFrame, 7560)
        XCTAssertGreaterThan(result.frame(at: result.startTick + 1, grid: grid), 7560)
        XCTAssertEqual(result.frame(at: 460, grid: grid), region.frame(at: 460, grid: grid))
        XCTAssertEqual(result.endFrame, 36442)
        XCTAssertEqual(result.trimmingSilence(around: signal, padding: 441, grid: grid), result)
        XCTAssertEqual(region.trimmingSilence(around: signal, padding: 44100, grid: grid), region)
        let transient = try await stem.signalRange(for: region, thresholdDB: -50)
        XCTAssertEqual(transient, 36000..<36001)
    }

    @MainActor
    func testSilenceTrimHandlesNoSignalInvalidThresholdAndCancellation() async throws {
        let stem = try fixture().stems[0]
        let region = stem.regions[0]
        let signal = try await stem.signalRange(for: region, thresholdDB: -6)
        XCTAssertNil(signal)
        do {
            _ = try await stem.signalRange(for: region, thresholdDB: .nan)
            XCTFail("Invalid threshold accepted")
        } catch AudioStem.NormalizationError.invalidThreshold { }
        let scan = Task { try await stem.signalRange(for: region, thresholdDB: -50) }
        scan.cancel()
        do {
            _ = try await scan.value
            XCTFail("Cancelled scan published a value")
        } catch is CancellationError { }
    }

    func testGainAndFadesReachSelectedBounceAtOriginalSourceOffsets() throws {
        let song = try fixture()
        let output = temporaryWAV()
        try MIDITransport.renderWAV(song, to: output, range: 120..<960, tail: false, floatingPoint: true)
        let file = try AVAudioFile(forReading: output)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100))
        try file.read(into: buffer)
        let channels = try XCTUnwrap(buffer.floatChannelData)
        let firstFrame = 5513
        XCTAssertEqual(Int(buffer.frameLength), 44100 - firstFrame)
        guard Int(buffer.frameLength) >= 44100 - firstFrame else { return }
        let level = Float(pow(10.0, 6.0 / 20)) * 0.25
        for (position, gain) in [(5513, Float(0.5)), (11025, 1), (16000, 1), (33074, 1), (38588, 0.5), (44099, 0)] {
            XCTAssertEqual(channels[0][position - firstFrame], level * gain, accuracy: 0.001)
            XCTAssertEqual(channels[1][position - firstFrame], -level * gain / 2, accuracy: 0.001)
        }
    }

    func testSeekIntoFadeInBufferedAndStreamedCycles() throws {
        let song = try fixture()
        for end in [960, 2880] {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
            let engine = AVAudioEngine()
            let attached = try StemPlayer.attach(to: engine, song: song, cycle: 0..<end, elapsedTicks: 120)
            let player = try XCTUnwrap(attached.first)
            defer { engine.stop() }
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            try engine.start()
            player.node.play()
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
            let left = try XCTUnwrap(pcm.floatChannelData)[0]
            let level = Float(pow(10.0, 6.0 / 20)) * 0.25
            let length = 44100 * end / 960
            let envelope = try XCTUnwrap(song.stems[0].regions[0].envelope)
            for block in 0..<(length / 512 + 4) {
                XCTAssertEqual(try engine.renderOffline(512, to: pcm), .success)
                let offset = (5513 + block * 512) % length
                let expected = offset < 44100 ? level * envelope.factor(at: Int64(offset)) : 0
                XCTAssertEqual(left[0], expected, accuracy: 0.001)
            }
        }
    }

    func testEditedTransientSlicesMeetAtOneFrameAfterSeekAndCycleStart() throws {
        // At 44.1 kHz and 120 BPM the two relative tick intervals round one
        // sample too late and one too early, respectively, if rounded directly.
        for (origin, tick) in [(1, 105), (9, 100)] {
            var song = try fixture()
            let original = song.stems[0].regions[0]
            let grid = AudioFrameGrid(rate: 44100, tempoMap: song.tempoMap)
            song.stems[0].splitAtTransients(original, ticks: [tick], grid: grid)
            guard song.stems[0].regions.count == 2 else { return XCTFail("Expected two slices") }
            // Editing the far edge separates the players but leaves the shared fade-in intact.
            song.stems[0].regions[1].setFade(leading: false, frames: 4410)
            let cut = original.frame(at: tick, grid: grid)
            for end in [960, 2880] {
                let engine = AVAudioEngine()
                let players = try StemPlayer.attach(to: engine, song: song, cycle: origin..<end)
                guard players.count == 2 else { return XCTFail("Expected separate players") }
                let left = players[0], right = players[1]
                XCTAssertEqual(left.offset + Int64(left.count), cut)
                XCTAssertEqual(right.offset, cut)
                XCTAssertEqual(left.delay + Int64(left.count), right.delay)
                XCTAssertEqual(right.delay, cut - grid.frame(at: origin))
            }
            let resumed = try StemPlayer.attach(to: AVAudioEngine(), song: song, origin: origin,
                                                elapsedTicks: Double(tick - origin))
            XCTAssertEqual(resumed.map(\.offset), [cut])
        }
    }

    func testSplitPreservesFadeAndEditingOnlyOneSideSeparatesDecoders() throws {
        var song = try fixture()
        let original = song.stems[0].regions[0]
        try song.editAudio(original.id, .split(120))
        XCTAssertEqual(song.stems[0].playbackRegions(bpm: 120), [original])
        XCTAssertEqual(song.stems[0].regions[1].envelope?.factor(at: 5513) ?? -1, 0.5, accuracy: 0.001)
        song.stems[0].regions[1].envelope?.gainDB = -3
        XCTAssertEqual(song.stems[0].playbackRegions(bpm: 120).count, 2)
        let restored = try MIDIProject.read(MIDIProject(song).data())
        XCTAssertEqual(restored.composition, song)
        song.stems[0].regions[0].envelope?.gainDB = 13
        XCTAssertThrowsError(try MIDIProject(song).data())
        song.stems[0].regions[0].envelope = AudioEnvelope(fadeIn: 0..<44101)
        XCTAssertThrowsError(try MIDIProject(song).data())
    }

    func testTrimmingReanchorsFadesAndDuplicateKeepsEnvelope() throws {
        var song = try fixture()
        let part = song.stems[0].regions[0]
        let grid = AudioFrameGrid(rate: 44100, tempoMap: song.tempoMap)
        let trimmed = part.edited(.left, by: 480, grid: grid, frames: 44100, bars: 1, minimum: 60)
        XCTAssertEqual(trimmed.envelope?.fadeIn, 22050..<33075)
        XCTAssertEqual(trimmed.envelope?.fadeOut, 33075..<44100)
        song.stems[0].regions[0] = trimmed
        try song.editAudio(part.id, .duplicate)
        XCTAssertEqual(song.stems[0].regions.last?.envelope, trimmed.envelope)
        try song.editAudio(part.id, .restore)
        XCTAssertEqual(song.stems[0].regions.first, part)
    }
}

extension AudioEnvelopeTests {
    @MainActor
    func testTransientPreviewAndSingleUndoAcrossTempoChange() async throws {
        var song = try fixture { pcm in
            let samples = pcm.floatChannelData!
            for c in 0..<2 { samples[c].update(repeating: 0, count: 44100) }
            samples[1][999] = 1
            samples[1][6000] = -0.8
            samples[0][17384] = 1
            samples[1][21100] = -0.9
            samples[0][35000] = 0.01
            samples[0][40000] = 1
        }
        song.tempoEvents = [MIDITempoPoint(tick: 180, bpm: 90)]
        var region = song.stems[0].regions[0]
        region.firstFrame = 1000
        region.endFrame = 40000
        region.startTick = 100
        song.stems[0].regions = [region]
        let grid = AudioFrameGrid(rate: 44100, tempoMap: song.tempoMap)
        let events = try await song.stems[0].transients(for: region)
        XCTAssertEqual(events.map(\.frame), [6000, 17384, 21100, 35000])
        let cuts = region.transientCuts(events, sensitivity: 100, separationFrames: 4410, grid: grid)
        XCTAssertEqual(cuts.count, 3)
        XCTAssertEqual(region.transientCuts(events, sensitivity: 100, separationFrames: 441, grid: grid).count, 4)
        XCTAssertEqual(region.transientCuts(events, sensitivity: 0, separationFrames: 4410, grid: grid).count, 2)
        for (tick, onset) in zip(cuts, [Int64(6000), 17384, 35000]) {
            XCTAssertLessThanOrEqual(region.frame(at: tick, grid: grid), onset)
            XCTAssertGreaterThan(region.frame(at: tick + 1, grid: grid), onset)
        }
        let workspace = MIDIWorkspace(song)
        let manager = UndoManager()
        manager.groupsByEvent = false
        workspace.undoManager = manager
        manager.beginUndoGrouping()
        workspace.composition.stems[0].splitAtTransients(region, ticks: cuts, grid: grid)
        manager.endUndoGrouping()
        let split = workspace.composition
        let stem = split.stems[0]
        XCTAssertEqual(stem.regions.count, 4)
        XCTAssertEqual(Set(stem.regions.map(\.id)).count, 4)
        XCTAssertTrue(stem.regions.allSatisfy { $0.envelope == region.envelope })
        XCTAssertEqual(stem.playbackRegions(tempoMap: split.tempoMap), [region])
        XCTAssertEqual(try MIDIProject.read(MIDIProject(split).data()).composition, split)
        manager.undo()
        XCTAssertEqual(workspace.composition, song)
        XCTAssertFalse(manager.canUndo)
        manager.redo()
        XCTAssertEqual(workspace.composition, split)
    }

    @MainActor
    func testTransientScanRejectsSustainedSignalInvalidSplitsAndCancellation() async throws {
        let song = try fixture()
        var stem = song.stems[0]
        let region = stem.regions[0]
        let grid = AudioFrameGrid(rate: stem.rate, tempoMap: song.tempoMap)
        let events = try await stem.transients(for: region)
        XCTAssertTrue(region.transientCuts(events, sensitivity: 100, separationFrames: 441, grid: grid).isEmpty)
        for ticks in [[120, 120], [120, 80], [0], [960], Array(1...513)] {
            stem.splitAtTransients(region, ticks: ticks, grid: grid)
            XCTAssertEqual(stem.regions, [region])
        }
        let scan = Task { try await stem.transients(for: region) }
        scan.cancel()
        do {
            _ = try await scan.value
            XCTFail("Cancelled transient scan published cuts")
        } catch is CancellationError { }
    }
}
