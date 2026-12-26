import AVFoundation
import XCTest
@testable import Resona

final class ProjectHealthTests: XCTestCase {
    private let source = SoundBankSource(id: UUID(), name: "Strings.sf2", bookmark: Data([0]), scoped: false)
    private let component = HostedEffect.Component(subtype: 13, manufacturer: 82, name: "Room")

    func testCleanSongSkipsDiscovery() {
        let report = ProjectHealth.scan(MIDIComposition()) {
            XCTFail("No plug-ins to check")
            return []
        }
        XCTAssertTrue(report.isEmpty)
    }

    func testMissingResourcesAndBypassAreChannelSpecific() {
        var song = MIDIComposition()
        song.tracks[0].customPatch = SoundBankPatch(source: source, msb: 121, name: "Viola")
        var eq = ChannelEQ()
        eq.audioUnit = HostedEffect(component: component)
        song.tracks[0].equalizer = eq
        song.outputEQ = eq
        let stem = AudioStem(name: "Room.wav", bookmark: Data([0]), scoped: false,
                             rate: 44100, frames: 10, peaks: Data([0]), regions: [], equalizer: eq)
        song.stems = [stem]
        var calls = 0
        let report = ProjectHealth.scan(song) { calls += 1; return [] }
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(report.allSatisfy { $0.issue != nil })
        let id = song.tracks[0].id
        XCTAssertEqual(report.map(\.id), [.bank(id), .instrumentFX(id), .audio(stem.id), .audioFX(stem.id), .outputFX])
        ProjectHealth.Target.audioFX(stem.id).bypass(in: &song)
        XCTAssertEqual(song.stems[0].equalizer?.audioUnit?.bypassed, true)
        XCTAssertEqual(song.stems[0].equalizer?.audioUnit?.component, component)
        XCTAssertEqual(song.tracks[0].equalizer, eq)
        XCTAssertEqual(song.outputEQ, eq)
        let updated = ProjectHealth.scan(song) { [.init(subtype: 13, manufacturer: 82, name: "Renamed")] }
        XCTAssertEqual(updated.count, 4)
        XCTAssertEqual(updated.filter { $0.issue != nil }.map(\.id), [.bank(id), .audio(stem.id)])
    }

    func testBankReplacementMatchesMSBVariationAndProgram() {
        var track = MIDITrack()
        track.program = 41
        track.variation = 2
        track.customPatch = SoundBankPatch(source: source, msb: 121, name: "Viola")
        let patch = SoundBankPatch(source: source, msb: 121, name: "New Viola")
        let other = SoundBankPatch(source: source, msb: 120, name: "Drums")
        var voices = [patch.voice(program: 41, drums: false, bank: 0),
                      patch.voice(program: 42, drums: false, bank: 2),
                      other.voice(program: 41, drums: false, bank: 2)]
        XCTAssertNil(ProjectHealth.match(track, voices: voices))
        voices.append(patch.voice(program: 41, drums: false, bank: 2))
        XCTAssertEqual(ProjectHealth.match(track, voices: voices), patch)
    }

    func testRelinkAudioPreservesTrackAndRegionEdits() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        buffer.frameLength = 512
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        let region = AudioRegion(startTick: 480, firstFrame: 16, endFrame: 500)
        let stem = AudioStem(name: "Missing.wav", bookmark: Data([0]), scoped: false,
                             rate: 44100, frames: 512, peaks: Data([1]), regions: [region], pan: -0.5)
        var song = MIDIComposition()
        song.stems = [stem]
        try ProjectHealth.Target.audio(stem.id).relink(url, in: &song)
        XCTAssertEqual(song.stems[0].id, stem.id)
        XCTAssertEqual(song.stems[0].pan, stem.pan)
        XCTAssertEqual(song.stems[0].regions, [region])
        XCTAssertNil(try XCTUnwrap(ProjectHealth.scan(song).first).issue)
    }
}
