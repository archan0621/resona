import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum ScorePrint {
    enum Failure: LocalizedError {
        case invalidBars, rendering, printing

        var errorDescription: String? {
            switch self {
            case .invalidBars: "Choose one or more bars inside the current track."
            case .rendering: "The score could not be rendered as a PDF."
            case .printing: "The score could not be prepared for printing."
            }
        }
    }

    // A4 portrait in points. The bar renderer uses a fixed 500-point canvas.
    static let pageSize = CGSize(width: 595, height: 842)
    private static let margin: CGFloat = 40
    private static let contentWidth = pageSize.width - 2 * margin
    private static let firstSystem: CGFloat = 100
    private static let gap: CGFloat = 16
    static let usableHeight = pageSize.height - firstSystem - 76

    struct System {
        let bar: Int
        let crop: Range<CGFloat>
        let notes: [MIDINote]
        var height: CGFloat { crop.upperBound - crop.lowerBound }
    }

    static func glyphs(for system: System, meter: MIDIMeter, preferFlats: Bool) -> [ScoreGlyph] {
        let ticks = meter.range(ofBar: system.bar)
        let events = ScoreMeasure(notes: system.notes, ticks: ticks, meter: meter, preferFlats: preferFlats).events
        let original = ScoreGlyph.arrange(events: events, ticks: ticks, width: contentWidth, flats: preferFlats)
        // A chromatic chord can extend several head widths beyond its nominal onset.
        // Move both staves together and retain space for flags and the final barline.
        func fraction(_ glyph: ScoreGlyph) -> CGFloat {
            CGFloat(glyph.event.tick - ticks.lowerBound) / CGFloat(ticks.count)
        }
        var inset: CGFloat = 0
        for glyph in original where glyph.center.x > contentWidth - 26 {
            guard fraction(glyph) > 0 else { continue }
            inset = max(inset, (glyph.center.x - (contentWidth - 26)) / fraction(glyph))
        }

        // Mixed durations and beamed runs can point away from the staff. A triplet
        // below MIDI 0 would otherwise land outside the fixed 500-point canvas.
        var directions = [Int: Bool]()
        if original.contains(where: { $0.event.triplet && $0.event.baseDuration <= 60 }) {
            let beams = ScoreBeams(glyphs: original, meter: meter, ticks: ticks)
            let safe = (system.crop.lowerBound + 18)...(system.crop.upperBound - 18)
            for group in beams.groups where group.triplet && group.tips.contains(where: { !safe.contains($0.y) }) {
                for glyph in group.glyphs {
                    directions[glyph.event.tick * 2 + (glyph.event.bass ? 1 : 0)] = !group.stemUp
                }
            }
        }
        return original.map { glyph in
            let tick = glyph.event.tick
            let direction = directions[tick * 2 + (glyph.event.bass ? 1 : 0)]
            var point = glyph.center
            point.x -= min(inset, contentWidth / 2) * fraction(glyph)
            var up = direction ?? glyph.stemUp
            if point.y < 58 { up = false }
            if point.y > 442 { up = true }
            return ScoreGlyph(event: glyph.event, center: point, stemUp: up, showStem: glyph.showStem,
                              accidentalOffset: glyph.accidentalOffset)
        }
    }

    static func export(song: MIDIComposition, title: String, bars: Range<Int>,
                       preferFlats: Bool, printNow: Bool) throws {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = name.isEmpty ? "Untitled" : name
        if printNow {
            let data = try pdfData(song: song, title: heading, bars: bars, preferFlats: preferFlats)
            guard let document = PDFDocument(data: data),
                  let operation = document.printOperation(for: NSPrintInfo.shared,
                                                          scalingMode: .pageScaleDownToFit,
                                                          autoRotate: true) else { throw Failure.printing }
            operation.jobTitle = heading
            operation.showsPrintPanel = true
            operation.showsProgressPanel = true
            operation.run()
        } else {
            let panel = NSSavePanel()
            panel.title = "Export Score as PDF"
            panel.allowedContentTypes = [.pdf]
            panel.canCreateDirectories = true
            let leaf = heading.components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters))
                .joined(separator: " ")
            panel.nameFieldStringValue = leaf + " - Score.pdf"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let data = try pdfData(song: song, title: heading, bars: bars, preferFlats: preferFlats)
            try data.write(to: url, options: .atomic)
        }
    }

    static func pages(song: MIDIComposition, bars: Range<Int>, preferFlats: Bool) throws -> [[System]] {
        guard song.tracks.indices.contains(song.active), (1...1024).contains(song.bars),
              !bars.isEmpty, bars.lowerBound >= 0, bars.upperBound <= song.bars else { throw Failure.invalidBars }
        let notes = ScorePageIndex(track: song.current, meter: song.meter, bars: bars.upperBound).byBar
        var pages = [[System]]()
        var page = [System]()
        var used: CGFloat = 0
        for bar in bars {
            // Preserve the bar number, key, clefs and both staves even on an empty bar.
            // The longest stems carry triplet labels 48 points from the note head.
            var top: CGFloat = 144
            var bottom: CGFloat = 354
            for note in notes[bar] {
                let y = ScoreLayout.y(pitch: note.pitch, preferFlats: preferFlats) + 100
                top = min(top, y - 58)
                bottom = max(bottom, y + 58)
            }
            let system = System(bar: bar, crop: max(0, top)..<min(500, bottom), notes: notes[bar])
            if used + system.height > usableHeight {
                pages.append(page)
                page.removeAll(keepingCapacity: true)
                used = 0
            }
            page.append(system)
            used += system.height + gap
        }
        pages.append(page)
        return pages
    }

    static func pdfData(song: MIDIComposition, title: String, bars: Range<Int>, preferFlats: Bool) throws -> Data {
        let layout = try pages(song: song, bars: bars, preferFlats: preferFlats)
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        let data = NSMutableData()
        let metadata = [kCGPDFContextTitle as String: title, kCGPDFContextSubject as String: song.current.title]
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, metadata as CFDictionary)
        else { throw Failure.rendering }
        for (index, systems) in layout.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let first = systems.first, let last = systems.last else { throw Failure.rendering }
                context.beginPDFPage(nil)
                defer { context.endPDFPage() }
                let heading = PageHeading(title: title, track: song.current.title, bars: (first.bar + 1)...(last.bar + 1),
                                          page: index + 1, total: layout.count)
                    .frame(width: pageSize.width, height: pageSize.height)
                    .background(Color.white)
                try draw(heading, in: context)
                var top = firstSystem
                for system in systems {
                    let score = ScoreBar(song: song, bar: system.bar, width: contentWidth, preferFlats: preferFlats,
                                         suppliedGlyphs: glyphs(for: system, meter: song.meter, preferFlats: preferFlats))
                        .frame(width: contentWidth, height: 500)
                    context.saveGState()
                    defer { context.restoreGState() }
                    context.clip(to: CGRect(x: margin, y: pageSize.height - top - system.height,
                                            width: contentWidth, height: system.height))
                    context.translateBy(x: margin, y: pageSize.height - top - 500 + system.crop.lowerBound)
                    try draw(score, in: context)
                    top += system.height + gap
                }
            }
        }
        context.closePDF()
        return data as Data
    }

    private static func draw<Content: View>(_ view: Content, in context: CGContext) throws {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light).foregroundStyle(.black))
        var rendered = false
        renderer.render(rasterizationScale: 2) { size, paint in
            guard size.width > 0, size.height > 0 else { return }
            context.saveGState()
            paint(context)
            context.restoreGState()
            rendered = true
        }
        if !rendered { throw Failure.rendering }
    }

    private struct PageHeading: View {
        let title: String
        let track: String
        let bars: ClosedRange<Int>
        let page: Int
        let total: Int

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 22, weight: .semibold, design: .serif))
                Text(track).font(.system(size: 12, weight: .medium))
                Rectangle().frame(height: 0.6)
                Spacer()
                Rectangle().frame(height: 0.6)
                HStack {
                    Text(bars.lowerBound == bars.upperBound ? "Bar \(bars.lowerBound)" : "Bars \(bars.lowerBound)–\(bars.upperBound)")
                    Spacer()
                    Text("Page \(page) of \(total)")
                }.font(.system(size: 10).monospacedDigit())
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .padding(ScorePrint.margin)
        }
    }
}
