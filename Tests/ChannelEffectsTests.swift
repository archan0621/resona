import AVFoundation
import XCTest
@testable import Resona

final class ChannelEffectsTests: XCTestCase {
    func testAmbienceRoundTripAndEQResetRemainIndependent() throws {
        let old = try JSONEncoder().encode(ChannelEQ())
        XCTAssertNil(try JSONDecoder().decode(ChannelEQ.self, from: old).effects)
        var song = MIDIComposition()
        XCTAssertFalse(song.hasChannelEffects)
        var eq = ChannelEQ()
        eq.effects = ChannelEffects(delayMix: 25, milliseconds: 375, feedback: 42, reverbMix: 19, space: .plate)
        eq.gain = -4
        eq.bypassed = true
        song.current.equalizer = eq
        song.outputEQ = eq.replacingCurve()
        XCTAssertEqual(song.outputEQ?.gain, 0)
        XCTAssertEqual(song.outputEQ?.effects, eq.effects)
        XCTAssertTrue(song.hasChannelEffects)
        XCTAssertEqual(try MIDIProject.read(MIDIProject(song).data()).composition, song)
        song.current.equalizer?.effects?.feedback = 91
        XCTAssertThrowsError(try MIDIProject(song).data())
        XCTAssertFalse(ChannelEffects(milliseconds: 2001).valid)
        XCTAssertFalse(ChannelEffects(delayMix: -1).valid)
        XCTAssertFalse(ChannelEffects(lowPass: .nan).valid)
        XCTAssertFalse(ChannelEffects(reverbMix: .infinity).valid)
    }

    func testDelayAndReverbRenderOnTracksAndMasterAndBypassRestoresSource() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
        buffer.frameLength = 44100
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for i in 0..<44100 {
            let sample = i >= 2205 && i < 2646 ? Float(0.4 * sin(Double(i) * 0.1)) : 0
            channels[0][i] = sample
            channels[1][i] = sample
        }
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
            if #available(macOS 15, *) { file.close() }
        }
        var song = MIDIComposition(bars: 1)
        try song.addStems([AudioStem.read(url, at: 0)])
        func render() throws -> [Float] {
            let output = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".wav")
            defer { try? FileManager.default.removeItem(at: output) }
            try MIDITransport.renderWAV(song, to: output)
            let file = try AVAudioFile(forReading: output)
            try file.read(into: buffer, frameCount: 44100)
            return Array(UnsafeBufferPointer(start: channels[0], count: 44100))
        }
        func energy(_ samples: [Float], _ range: Range<Int>) -> Float {
            samples[range].reduce(0) { $0 + $1 * $1 }
        }
        let dry = try render()
        XCTAssertGreaterThan(energy(dry, 2000..<3000), 0.01)
        let echo = ChannelEQ(effects: ChannelEffects(delayMix: 70, milliseconds: 200, feedback: 0))
        song.stems[0].equalizer = echo
        let delayed = try render()
        XCTAssertGreaterThan(energy(delayed, 10500..<12000), 0.01)
        song.stems[0].equalizer?.effects?.bypassed = true
        let bypassed = try render()
        XCTAssertEqual(energy(bypassed, 0..<44100), energy(dry, 0..<44100), accuracy: 0.001)
        song.outputEQ = ChannelEQ(effects: ChannelEffects(reverbMix: 65, space: .hall))
        let wet = try render()
        XCTAssertGreaterThan(energy(wet, 6000..<42000), 0.001)
    }

    func testKeyboardMixUpdatesEffectsWithoutReplacingTheGraph() {
        let engine = AVAudioEngine()
        let levels = MixerLevels()
        var song = MIDIComposition()
        _ = levels.destination(song.current.id, in: engine)
        let delays = engine.attachedNodes.compactMap { $0 as? AVAudioUnitDelay }
        let rooms = engine.attachedNodes.compactMap { $0 as? AVAudioUnitReverb }
        XCTAssertEqual(delays.count, 2)
        XCTAssertEqual(rooms.count, 2)
        song.current.equalizer = ChannelEQ(effects: ChannelEffects(delayMix: 41))
        song.outputEQ = ChannelEQ(effects: ChannelEffects(reverbMix: 27))
        levels.apply(song.monitorMix, to: song.current.id)
        XCTAssertEqual(delays.filter { !$0.bypass }.map(\.wetDryMix), [41])
        XCTAssertEqual(rooms.filter { !$0.bypass }.map(\.wetDryMix), [27])
        song.current.equalizer = nil
        song.outputEQ = nil
        levels.apply(song.monitorMix, to: song.current.id)
        XCTAssertTrue(delays.allSatisfy(\.bypass))
        XCTAssertTrue(rooms.allSatisfy(\.bypass))
        levels.remove(song.current.id, from: engine)
        XCTAssertEqual(engine.attachedNodes.filter { $0 is AVAudioUnitDelay }.count, 1)
        XCTAssertEqual(engine.attachedNodes.filter { $0 is AVAudioUnitReverb }.count, 1)
    }
}
