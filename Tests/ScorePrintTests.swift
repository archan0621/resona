import PDFKit
import XCTest
@testable import Resona

final class ScorePrintTests: XCTestCase {
    @MainActor
    func testScorePreviewAttachment() throws {
        let beat = MIDIComposition.ticksPerBeat
        let bar = MIDIComposition.ticksPerBar
        var song = MIDIComposition(bars: 3, notes: [
            .init(pitch: 57, startTick: 0, durationTicks: beat * 2),
            .init(pitch: 62, startTick: 0, durationTicks: beat),
            .init(pitch: 66, startTick: 0, durationTicks: beat),
            .init(pitch: 69, startTick: 0, durationTicks: beat),
            .init(pitch: 65, startTick: beat * 2, durationTicks: beat / 2),
            .init(pitch: 73, startTick: bar - beat, durationTicks: beat * 2),
            .init(pitch: 58, startTick: bar + beat, durationTicks: beat),
            .init(pitch: 76, startTick: bar + beat * 2, durationTicks: beat / 2),
            .init(pitch: 57, startTick: bar * 2 + beat, durationTicks: beat * 2)
        ])
        song.tracks[0].name = "Piano"
        let data = try ScorePrint.pdfData(song: song, title: "Score Preview", bars: 0..<3, preferFlats: false)
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = "Score Preview.pdf"
        attachment.lifetime = .keepAlways
        add(attachment)
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(document.pageCount, 1)
        XCTAssertNotNil(document.page(at: 0))
    }

    @MainActor
    func testPaginationUsesOnlyCurrentTrackAndKeepsTiedNotesAtRangeBoundary() throws {
        let length = MIDIComposition.ticksPerBar
        let held = MIDINote(pitch: 60, startTick: length - 10, durationTicks: 150)
        var song = MIDIComposition(bars: 9, notes: [.init(pitch: 127, startTick: 0, durationTicks: length * 9)])
        song.tracks.append(MIDITrack(notes: [held]))
        song.active = 1
        let pages = try ScorePrint.pages(song: song, bars: 1..<8, preferFlats: true)
        XCTAssertEqual(pages.map { $0.map(\.bar) }, [[1, 2, 3], [4, 5, 6], [7]])
        XCTAssertEqual(pages.first?.first?.notes, [held])
        XCTAssertTrue(pages.flatMap { $0 }.dropFirst().allSatisfy { $0.notes.isEmpty })
    }

    @MainActor
    func testExtremePitchSystemsDoNotSplitOrClip() throws {
        let length = MIDIComposition.ticksPerBar
        let song = MIDIComposition(bars: 3, notes: [
            .init(pitch: 0, startTick: 0, durationTicks: length * 3),
            .init(pitch: 127, startTick: 0, durationTicks: length * 3)
        ])
        let pages = try ScorePrint.pages(song: song, bars: 0..<3, preferFlats: false)
        XCTAssertEqual(pages.map { $0.map(\.bar) }, [[0], [1], [2]])
        for system in pages.flatMap({ $0 }) {
            XCTAssertEqual(system.crop, 0..<500)
            XCTAssertLessThanOrEqual(system.height, ScorePrint.usableHeight)
        }
    }

    @MainActor
    func testPrintKeepsExtremeTripletsAndFinalChromaticChordInsidePage() throws {
        let end = MIDIComposition.ticksPerBar
        let song = MIDIComposition(bars: 1, notes: [
            .init(pitch: 0, startTick: 0, durationTicks: 20),
            .init(pitch: 12, startTick: 0, durationTicks: 30),
            .init(pitch: 115, startTick: 0, durationTicks: 30),
            .init(pitch: 127, startTick: 0, durationTicks: 20),
            .init(pitch: 67, startTick: end - 40, durationTicks: 20),
            .init(pitch: 60, startTick: end - 1, durationTicks: 1),
            .init(pitch: 61, startTick: end - 1, durationTicks: 1),
            .init(pitch: 62, startTick: end - 1, durationTicks: 1)
        ])
        for flats in [false, true] {
            let pages = try ScorePrint.pages(song: song, bars: 0..<1, preferFlats: flats)
            let system = try XCTUnwrap(pages.first?.first)
            let glyphs = ScorePrint.glyphs(for: system, meter: song.meter, preferFlats: flats)
            let attacks = glyphs.filter { $0.event.pitch != nil }
            XCTAssertEqual(attacks.count, song.current.notes.count)
            for pitch in [0, 127] {
                let edge = try XCTUnwrap(attacks.first { $0.event.pitch == pitch })
                XCTAssertTrue(edge.event.triplet)
                let number = edge.center.y + (edge.stemUp ? -48 : 48)
                XCTAssertTrue(system.crop.contains(number - 8))
                XCTAssertTrue(system.crop.contains(number + 8))
                XCTAssertEqual(edge.center.y, ScoreLayout.y(pitch: pitch, preferFlats: flats) + 100)
            }
            let preceding = try XCTUnwrap(attacks.first { $0.event.pitch == 67 })
            let chord = attacks.filter { $0.event.tick == end - 1 }
            XCTAssertEqual(chord.count, 3)
            XCTAssertEqual(Set(chord.map { $0.center.x }).count, 3)
            XCTAssertTrue(chord.allSatisfy { $0.center.x > preceding.center.x && $0.center.x <= 489.01 })
        }
    }

    @MainActor
    func testExtremeBeamedTripletStaysInsideCanvas() throws {
        let song = MIDIComposition(bars: 1, notes: [
            .init(pitch: 60, startTick: 0, durationTicks: 20),
            .init(pitch: 127, startTick: 20, durationTicks: 20),
            .init(pitch: 60, startTick: 40, durationTicks: 20)
        ])
        let pages = try ScorePrint.pages(song: song, bars: 0..<1, preferFlats: false)
        let system = try XCTUnwrap(pages.first?.first)
        let glyphs = ScorePrint.glyphs(for: system, meter: song.meter, preferFlats: false)
        let beams = ScoreBeams(glyphs: glyphs, meter: song.meter, ticks: song.meter.range(ofBar: 0))
        let beam = try XCTUnwrap(beams.groups.first)
        XCTAssertTrue(beam.triplet)
        XCTAssertTrue(beam.tips.allSatisfy { system.crop.contains($0.y - 18) && system.crop.contains($0.y + 18) })
    }

    @MainActor
    func testPDFHasA4PagesAndVisibleStaffLinesAcrossPageBreak() throws {
        var song = MIDIComposition(bars: 5, notes: [.init(pitch: 60, startTick: 1920)])
        song.tracks[0].name = "Piano"
        let data = try ScorePrint.pdfData(song: song, title: "Practice", bars: 1..<5, preferFlats: false)
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(document.pageCount, 2)
        XCTAssertEqual(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Practice")
        for index in 0..<document.pageCount {
            let page = try XCTUnwrap(document.page(at: index))
            XCTAssertEqual(page.bounds(for: .mediaBox).size, ScorePrint.pageSize)
            let width = Int(ScorePrint.pageSize.width)
            let height = Int(ScorePrint.pageSize.height)
            let bitmap = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
            bitmap.setFillColor(gray: 1, alpha: 1)
            bitmap.fill(CGRect(origin: .zero, size: ScorePrint.pageSize))
            bitmap.drawPDFPage(try XCTUnwrap(page.pageRef))
            let pixels = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
            // Each system has ten full-width staff lines; tolerate subpixel antialiasing.
            var lines = 0
            var previous = false
            for y in 100..<(height - 76) {
                let dark = (100..<(width - 100)).filter { pixels[y * width + $0] < 220 }.count
                if dark > 300 && !previous { lines += 1 }
                previous = dark > 300
            }
            XCTAssertEqual(lines, index == 0 ? 30 : 10)
        }
    }

    @MainActor
    func testInvalidRangesFailBeforeRendering() {
        let song = MIDIComposition(bars: 2)
        for bars in [0..<0, -1..<1, 1..<3] {
            XCTAssertThrowsError(try ScorePrint.pdfData(song: song, title: "Invalid", bars: bars, preferFlats: false))
        }
    }
}
