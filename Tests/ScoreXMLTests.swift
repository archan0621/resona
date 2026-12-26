import Foundation
import XCTest
@testable import Resona

final class ScoreXMLTests: XCTestCase {
    private func document(_ song: MIDIComposition, _ bars: Range<Int>, flats: Bool = false) throws -> XMLDocument {
        let data = try ScoreXML.data(song: song, title: "A & <B> \"C\"\u{1}", bars: bars, preferFlats: flats)
        return try XMLDocument(data: data, options: [])
    }

    private func values(_ xml: XMLDocument, _ path: String) throws -> [String] {
        try xml.nodes(forXPath: path).compactMap(\.stringValue)
    }

    func testActiveTrackEscapedNamesChordsStaffAndOverlappingVoices() throws {
        var song = MIDIComposition(notes: [.init(pitch: 0, startTick: 0)])
        song.tracks.append(MIDITrack(notes: [
            .init(pitch: 61, startTick: 0),
            .init(pitch: 65, startTick: 0),
            .init(pitch: 48, startTick: 0),
            .init(pitch: 72, startTick: 120, durationTicks: 240),
            .init(pitch: 70, startTick: 600, muted: true)
        ], name: "Keys <A&B>"))
        song.active = 1
        let xml = try document(song, 0..<1, flats: true)
        XCTAssertEqual(xml.rootElement()?.name, "score-partwise")
        XCTAssertEqual(try values(xml, "//work-title"), ["A & <B> \"C\""])
        XCTAssertEqual(try values(xml, "//part-name"), ["Keys <A&B>"])
        XCTAssertEqual(try values(xml, "//clef/sign"), ["G", "F"])
        XCTAssertEqual(try values(xml, "//note[pitch]/staff"), ["1", "1", "2", "1"])
        XCTAssertEqual(try values(xml, "//note[chord]/pitch/step"), ["F"])
        XCTAssertEqual(try values(xml, "//note[pitch/alter=-1]/pitch/step"), ["D"])
        XCTAssertEqual(try values(xml, "//backup/duration"), ["1920", "1920"])
        for voice in 1...3 {
            let durations = try values(xml, "//note[voice=\(voice) and not(chord)]/duration")
            XCTAssertEqual(durations.compactMap(Int.init).reduce(0, +), 1920)
        }
    }

    func testTiesAtMeterChangeAndNoDanglingTiesForBarExcerpt() throws {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 1920, meter: .init(3, 4))])
        var song = MIDIComposition(bars: 3, notes: [.init(pitch: 61, startTick: 1680, durationTicks: 480)], meter: meter)
        song.tempoEvents = [.init(tick: 960, bpm: 110), .init(tick: 2160, bpm: 90)]
        song.setKey(.init(fifths: -3, minor: true), at: 1920)
        let xml = try document(song, 0..<3)
        XCTAssertEqual(try values(xml, "//time/beats"), ["4", "3"])
        XCTAssertEqual(try values(xml, "//tie/@type"), ["start", "stop"])
        XCTAssertEqual(try values(xml, "//notations/tied/@type"), ["start", "stop"])
        XCTAssertEqual(try values(xml, "//note[pitch]/duration"), ["240", "240"])
        XCTAssertEqual(try values(xml, "//measure[3]/note[rest]/duration"), ["1440", "1440"])
        let excerpt = try document(song, 1..<2)
        XCTAssertEqual(try values(excerpt, "//sound/@tempo"), ["110", "90"])
        XCTAssertEqual(try values(excerpt, "//direction/offset"), ["240"])
        XCTAssertEqual(try values(excerpt, "//key/fifths"), ["-3"])
        XCTAssertEqual(try values(excerpt, "//pitch/alter"), ["1"])
        XCTAssertTrue(try excerpt.nodes(forXPath: "//tie | //tied").isEmpty)
    }

    func testMidSongTruncationKeepsItsNumberEvenAtStartOfExcerpt() throws {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 2400, meter: .init(3, 4))])
        let song = MIDIComposition(bars: 3, meter: meter)
        let xml = try document(song, 1..<3)
        XCTAssertEqual(try values(xml, "//measure/@number"), ["2", "3"])
        XCTAssertTrue(try values(xml, "//measure/@implicit").isEmpty)
        XCTAssertEqual(try values(xml, "//measure[1]/backup/duration"), ["480"])
    }

    func testPartialMeasureHarmonyTripletsAndExactRecordedGate() throws {
        let meter = MIDIMeter(4, 4, changes: [.init(tick: 900, meter: .init(6, 8))])
        var song = MIDIComposition(bars: 2, notes: [
            .init(pitch: 62, startTick: 0, durationTicks: 160),
            .init(pitch: 59, startTick: 120, durationTicks: 173)
        ], meter: meter)
        song.chords = [.init(chord: .init(root: 1, quality: .minor7, bass: 4), startTick: 120, durationTicks: 600)]
        let xml = try document(song, 0..<2)
        XCTAssertEqual(try values(xml, "//measure/@number"), ["0", "1"])
        XCTAssertEqual(try values(xml, "//measure[@implicit='yes']/@number"), ["0"])
        let excerpt = try document(song, 1..<2)
        XCTAssertEqual(try values(excerpt, "//measure/@number"), ["1"])
        XCTAssertTrue(try values(excerpt, "//measure/@implicit").isEmpty)
        XCTAssertEqual(try values(xml, "//time/beat-type"), ["4", "8"])
        XCTAssertEqual(try values(xml, "//note[pitch]/duration"), ["160", "173"])
        XCTAssertEqual(try values(xml, "//time-modification/actual-notes").first, "3")
        XCTAssertEqual(try values(xml, "//harmony/kind"), ["minor-seventh"])
        XCTAssertEqual(try values(xml, "//harmony/bass/bass-step"), ["E"])
        XCTAssertEqual(try values(xml, "//harmony/offset"), ["120"])
        XCTAssertThrowsError(try document(song, 0..<0))
        XCTAssertThrowsError(try document(song, 1..<3))
    }
}
