import AVFoundation
import XCTest
@testable import Resona

final class SessionPlaybackTests: XCTestCase {
    private func arrangement() -> MIDIComposition {
        var song = MIDIComposition(bpm: 120, bars: 1)
        song.chords = [ChordBlock(chord: MIDIChord(root: 0, quality: .major, bass: 0),
                                  startTick: 0, durationTicks: song.endTick)]
        for role in [SessionRole.drums, .bass, .keys] {
            var settings = SessionSettings()
            settings.role = role
            settings.swing = 0.3
            let part = SessionArrangement(ticks: 0..<song.endTick, meter: song.meter,
                                          chords: song.chords, settings: settings)
            let notes = part.generate()
            XCTAssertFalse(notes.isEmpty, role.rawValue)
            XCTAssertTrue(song.commitSession(part, notes: notes, replace: false), role.rawValue)
        }
        song.deleteTrack(0)
        XCTAssertEqual(song.tracks.count, 3)
        return song
    }

    func testEveryGeneratedInstrumentBouncesAudibleStereoAudioInIsolation() throws {
        let song = arrangement()
        for track in song.tracks {
            var isolated = song
            isolated.tracks = [track]
            isolated.active = 0
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
            defer { try? FileManager.default.removeItem(at: url) }
            try MIDITransport.renderWAV(isolated, to: url, range: 0..<960, tail: false)
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(file.length, 44100, track.title)
            XCTAssertEqual(file.processingFormat.channelCount, 2, track.title)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100))
            try file.read(into: buffer)
            let audio = try XCTUnwrap(buffer.floatChannelData)
            var peak: Float = 0
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = UnsafeBufferPointer(start: audio[channel], count: Int(buffer.frameLength))
                XCTAssertTrue(samples.allSatisfy(\.isFinite), track.title)
                for sample in samples { peak = max(peak, abs(sample)) }
            }
            XCTAssertGreaterThan(peak, 0.001, track.title)
        }
    }

    func testGeneratedBandRoundTripsThroughMIDIWithTimingVelocityAndInstruments() throws {
        let song = arrangement()
        let imported = try MIDIComposition.readMIDI(song.midiData())
        XCTAssertEqual(imported.bpm, song.bpm)
        XCTAssertEqual(imported.meter, song.meter)
        XCTAssertEqual(imported.tracks.map(\.drums), [true, false, false])
        XCTAssertEqual(imported.tracks.map(\.program), [0, 33, 0])
        XCTAssertEqual(imported.tracks.first?.sourceChannel, 9)
        XCTAssertEqual(Set(imported.tracks.compactMap(\.sourceChannel)).count, 3)

        // A sequencer may return simultaneous attacks in a different order.
        func events(_ track: MIDITrack) -> [[Int]] {
            track.notes.map { [$0.startTick, $0.pitch, $0.durationTicks, $0.velocity] }
                .sorted { $0.lexicographicallyPrecedes($1) }
        }
        for (before, after) in zip(song.tracks, imported.tracks) {
            XCTAssertEqual(events(after), events(before), before.title)
        }
    }
}
