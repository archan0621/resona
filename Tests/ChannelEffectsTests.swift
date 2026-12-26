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

extension ChannelEffectsTests {
    @MainActor
    func testProcessingPresetsCopyAndPersistWithoutSharingMutableState() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Presets.plist")
        let library = ChannelPresetLibrary(file: file)
        let state = try PropertyListSerialization.data(fromPropertyList: ["gain": 0.25], format: .binary, options: 0)
        let insert = HostedEffect(component: .init(subtype: 1, manufacturer: 2, name: "Test Insert"),
                                  state: state, bypassed: true)
        var eq = ChannelEQ(effects: ChannelEffects(delayMix: 20, reverbMix: 42, space: .chamber), audioUnit: insert)
        eq.bands[2].gain = -3
        let original = eq
        library.copy(eq)
        try library.save(eq, name: "  보컬 Room  ")
        eq.bands[2].gain = 6
        eq.effects?.reverbMix = 1
        XCTAssertEqual(library.clipboard, original)
        let restored = ChannelPresetLibrary(file: file)
        XCTAssertNil(restored.clipboard)
        let entry = try XCTUnwrap(restored.matching("보컬 room"))
        XCTAssertEqual(entry.name, "보컬 Room")
        XCTAssertEqual(entry.processing, original)
        XCTAssertThrowsError(try restored.save(eq, name: "보컬 ROOM"))
        try restored.save(eq, name: "보컬 ROOM", replacing: entry.id)
        XCTAssertEqual(restored.entries.count, 1)
        XCTAssertEqual(restored.entries.first?.processing, eq)
        try restored.remove(entry)
        XCTAssertEqual(restored.entries.count, 1)
        try restored.remove(try XCTUnwrap(restored.entries.first))
        XCTAssertTrue(ChannelPresetLibrary(file: file).entries.isEmpty)
        restored.copy(nil)
        XCTAssertEqual(restored.clipboard, ChannelEQ())
    }

    @MainActor
    func testPresetLibraryProtectsCorruptFilesAndRejectsInvalidInput() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Presets.plist")
        let library = ChannelPresetLibrary(file: file)
        for invalid in ["", "   ", "a\nb", String(repeating: "a", count: 65)] {
            XCTAssertThrowsError(try library.save(nil, name: invalid))
        }
        XCTAssertThrowsError(try library.save(ChannelEQ(gain: 100), name: "Invalid gain"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try library.save(nil, name: "Clean")
        let bad = Data("Damaged archive".utf8)
        try bad.write(to: file)
        let restored = ChannelPresetLibrary(file: file)
        XCTAssertNotNil(restored.loadError)
        XCTAssertThrowsError(try restored.save(nil, name: "Clean"))
        XCTAssertEqual(try Data(contentsOf: file), bad)
        let blocked = ChannelPresetLibrary(file: file.appendingPathComponent("Child"))
        XCTAssertThrowsError(try blocked.save(nil, name: "No write"))
        XCTAssertTrue(blocked.entries.isEmpty)
    }
}
