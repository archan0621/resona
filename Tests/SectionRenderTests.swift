import AVFoundation
import XCTest
@testable import Resona

final class SectionRenderTests: XCTestCase {
    private func source(at url: URL, frames: Int, tick: Int) throws -> AudioStem {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData)
        // Distinct patterns expose single-frame shifts and swapped stereo channels.
        for i in 0..<frames {
            samples[0][i] = Float((i * 37) % 257 - 128) / 512
            samples[1][i] = Float((i * 23) % 97 - 48) / 256
        }
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        return try AudioStem.read(url, at: tick)
    }

    private func render(_ song: MIDIComposition, in folder: URL) throws -> [[Float]] {
        let url = folder.appendingPathComponent(UUID().uuidString + ".wav")
        try MIDITransport.renderWAV(song, to: url, tail: false, floatingPoint: true)
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.processingFormat.sampleRate, 44_100)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                   frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        XCTAssertEqual(Int64(buffer.frameLength), file.length)
        let channels = try XCTUnwrap(buffer.floatChannelData)
        return (0..<Int(file.processingFormat.channelCount)).map {
            Array(UnsafeBufferPointer(start: channels[$0], count: Int(buffer.frameLength)))
        }
    }

    private func check(_ song: MIDIComposition, in folder: URL, against original: [[Float]],
                       order: [Range<Int>], line: UInt = #line) throws {
        let actual = try render(song, in: folder)
        XCTAssertEqual(actual.count, 2, line: line)
        for (channel, pair) in zip(original, actual).enumerated() {
            let expected = order.flatMap { pair.0[$0] }
            XCTAssertEqual(pair.1.count, expected.count, line: line)
            for (index, samples) in zip(expected, pair.1).enumerated() {
                guard abs(samples.0 - samples.1) <= 0.00001 else {
                    XCTFail("Channel \(channel), frame \(index): expected \(samples.0), got \(samples.1)", line: line)
                    break
                }
            }
        }
    }

    @MainActor
    func testMovedCopiedAndDeletedSectionsRenderOriginalStereoSamplesAfterReopening() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        var song = MIDIComposition(bpm: 120, bars: 3, meter: MIDIMeter(1, 4))
        song.tempoEvents = [.init(tick: 480, bpm: 60), .init(tick: 960, bpm: 150)]
        let sections = ["A", "B", "C"].enumerated().map {
            SongSection(name: $0.element, start: $0.offset, length: 1)
        }
        song.sections = sections
        // The first cut passes through the fade-in, the second through the fade-out.
        var bed = try source(at: folder.appendingPathComponent("bed.wav"), frames: 90_000, tick: 48)
        bed.regions[0].firstFrame = 1_024
        bed.regions[0].endFrame = 81_024
        bed.regions[0].envelope = AudioEnvelope(fadeIn: 1_024..<30_000, fadeOut: 58_000..<81_024)
        var accent = try source(at: folder.appendingPathComponent("accent.wav"), frames: 12_100, tick: 1_080)
        accent.volume = 0.5
        song.stems = [bed, accent]

        // One quarter at each tempo, calculated independently of the arrangement grid.
        let a = 0..<22_050
        let b = 22_050..<66_150
        let c = 66_150..<83_790
        let original = try render(song, in: folder)
        guard original.count == 2, original.allSatisfy({ $0.count == c.upperBound }) else {
            return XCTFail("Expected 83,790 stereo frames before editing")
        }
        for channel in original {
            for range in [a, b, c] {
                XCTAssertTrue(channel[range].contains { abs($0) > 0.05 })
            }
        }

        try song.editSection(.move(sections[0].id, 3, copy: false))
        try check(song, in: folder, against: original, order: [b, c, a])
        try song.editSection(.move(sections[1].id, 3, copy: true))
        try check(song, in: folder, against: original, order: [b, c, a, b])
        try song.editSection(.delete(sections[2].id))
        XCTAssertEqual(song.stems.map(\.id), [bed.id, accent.id])
        accent.regions = []
        XCTAssertEqual(song.stems.last, accent)

        let project = folder.appendingPathComponent("sections.resona")
        try MIDIProjectSession().write(song, to: project, replacing: true)
        let opened = try MIDIProjectSession().open(project)
        XCTAssertEqual(opened, song)
        try check(opened, in: folder, against: original, order: [b, a, b])
    }
}
