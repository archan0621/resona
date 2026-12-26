import AVFoundation
import XCTest
@testable import Resona

final class HostedEffectTests: XCTestCase {
    func testInsertValidationAndBypassOfMissingEffect() throws {
        var value = HostedEffect(component: .init(subtype: 123, manufacturer: 456, name: "Missing effect"))
        let engine = AVAudioEngine()
        let insert = HostedInsert(engine: engine, output: engine.mainMixerNode, format: nil)
        insert.update(value)
        XCTAssertNotNil(insert.issue)
        value.bypassed = true
        insert.update(value)
        XCTAssertNil(insert.issue)
        value.state = Data([1, 2, 3])
        XCTAssertFalse(value.valid)
        insert.detach()
    }
}

extension HostedEffectTests {
    @MainActor
    func testStereoInsertSavesLowPassAndProcessesOfflineAudio() async throws {
        let components = await Task.detached { HostedEffect.Component.discover() }.value
        let filter = try XCTUnwrap(components.first {
            $0.manufacturer == kAudioUnitManufacturer_Apple && $0.subtype == kAudioUnitSubType_LowPassFilter
        })
        let choice = HostedEffect(component: filter)
        let editor = try await choice.load()
        let cutoff = try XCTUnwrap(editor.auAudioUnit.parameterTree?.parameter(withAddress: 0))
        cutoff.value = 150
        let saved = try choice.snapshot(editor)
        let copy = try JSONDecoder().decode(HostedEffect.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(copy, saved)
        let loaded = try await copy.load()
        let restored = try XCTUnwrap(loaded.auAudioUnit.parameterTree?.parameter(withAddress: 0))
        XCTAssertEqual(restored.value, 150, accuracy: 1)
        try verifyOfflineRender(copy)
    }

    @MainActor
    private func verifyOfflineRender(_ copy: HostedEffect) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let engine = AVAudioEngine()
        let strip = EqualizerBus(engine: engine, output: engine.mainMixerNode, format: format)
        let insert = strip.insert
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: strip.input, format: format)
        insert.update(copy)
        if let issue = insert.issue { throw issue }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let source = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        source.frameLength = 1024
        for index in 0..<1024 {
            for channel in 0...1 {
                source.floatChannelData![channel][index] = Float(sin(2 * .pi * 128 * Double(index) / 1024)) * 0.25
            }
        }
        player.scheduleBuffer(source, at: nil, options: .loops, completionHandler: nil)
        try engine.start()
        defer { engine.stop() }
        player.play()
        let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        func level() throws -> Float {
            for _ in 0..<5 { XCTAssertEqual(try engine.renderOffline(1024, to: output), .success) }
            return StereoPeak(output).left
        }
        XCTAssertLessThan(try level(), 0.01)
        var bypass = copy
        bypass.bypassed = true
        insert.update(bypass)
        XCTAssertGreaterThan(try level(), 0.2)
    }
}
