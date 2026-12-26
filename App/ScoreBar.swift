import SwiftUI

struct ScorePageIndex {
    let byBar: [[MIDINote]]

    func selection(in box: CGRect, width: CGFloat, meter: MIDIMeter, flats: Bool) -> Set<UUID> {
        let first = max(0, Int(floor(box.minX / width)))
        let end = min(byBar.count, Int(floor(box.maxX / width)) + 1)
        guard first < end else { return [] }
        var ids = Set<UUID>()
        for bar in first..<end {
            let ticks = meter.range(ofBar: bar)
            let events = ScoreMeasure(notes: byBar[bar], ticks: ticks, meter: meter, preferFlats: flats).events
            let local = box.offsetBy(dx: -CGFloat(bar) * width, dy: 0)
            for glyph in ScoreGlyph.arrange(events: events, ticks: ticks, width: width, flats: flats) {
                if let id = glyph.event.id, local.contains(glyph.center) { ids.insert(id) }
            }
        }
        return ids
    }

    init(track: MIDITrack, meter: MIDIMeter, bars: Int) {
        var buckets = Array(repeating: [MIDINote](), count: bars)
        let end = meter.tick(atBar: bars)
        let regions = track.regionLayout ?? []
        func collect(_ note: MIDINote) {
            let stop = min(end, note.startTick + note.durationTicks)
            guard note.startTick >= 0, note.startTick < stop else { return }
            for bar in meter.bar(at: note.startTick)...meter.bar(at: stop - 1) where bar < bars {
                buckets[bar].append(note)
            }
        }
        for var note in track.notes {
            var lo = 0, hi = regions.count
            while lo < hi {
                let middle = (lo + hi) / 2
                if regions[middle].endTick <= note.startTick { lo = middle + 1 } else { hi = middle }
            }
            guard lo < regions.count, regions[lo].ticks.contains(note.startTick) else {
                collect(note)
                continue
            }
            let region = regions[lo]
            if region.isMuted { note.muted = true }
            if let period = region.loopPeriod, period > 0, note.startTick < region.sourceEnd {
                note.durationTicks = min(note.durationTicks, region.sourceEnd - note.startTick)
                let length = note.durationTicks
                // Linked copies share a selection identity with the source in the piano roll.
                while note.startTick < min(region.endTick, end) {
                    note.durationTicks = min(length, region.endTick - note.startTick)
                    collect(note)
                    note.startTick += period
                }
            } else { collect(note) }
        }
        byBar = buckets
    }
}

final class ScoreIndexCache {
    private var last: (track: MIDITrack, meter: MIDIMeter, bars: Int, index: ScorePageIndex)?

    func index(for song: MIDIComposition) -> ScorePageIndex {
        let track = song.current
        if let last, last.track.id == track.id, last.bars == song.bars, last.meter == song.meter,
           last.track.notes == track.notes, last.track.regionLayout == track.regionLayout {
            return last.index
        }
        let result = ScorePageIndex(track: track, meter: song.meter, bars: song.bars)
        last = (track, song.meter, song.bars, result)
        return result
    }
}

struct ScoreGlyph {
    let event: ScoreEvent
    let center: CGPoint
    let stemUp: Bool
    let showStem: Bool
    let accidentalOffset: CGFloat

    static func arrange(events: [ScoreEvent], ticks: Range<Int>, width: CGFloat, flats: Bool) -> [Self] {
        var glyphs = [Self]()
        let groups = Dictionary(grouping: events) { $0.tick * 2 + ($0.bass ? 1 : 0) }
        for key in groups.keys.sorted() {
            let group = groups[key]!.sorted { ($0.pitch ?? 0) < ($1.pitch ?? 0) }
            let middle: CGFloat = group[0].bass ? 210 : 120
            let heights = group.map { event in
                event.pitch.map { ScoreLayout.y(pitch: $0, preferFlats: flats) } ?? middle
            }
            let up = heights.reduce(0, +) / CGFloat(group.count) >= middle
            let sameLength = group.allSatisfy { $0.duration == group[0].duration }
            var heads: [CGFloat] = []
            var columns: [CGFloat] = []
            for (i, event) in group.enumerated() {
                let y = heights[i]
                if event.pitch == nil && event.duration < 30 && event.duration < ticks.count { continue }
                var head = 0
                while head < heads.count && abs(heads[head] - y) < 9 { head += 1 }
                if head == heads.count { heads.append(y) } else { heads[head] = y }
                let shift = CGFloat(head) * 10
                let x = ScoreLayout.x(tick: event.tick, ticks: ticks, width: width)
                var column = 0
                if event.accidental != nil {
                    while column < columns.count && abs(columns[column] - y) < 18 { column += 1 }
                    if column == columns.count { columns.append(y) } else { columns[column] = y }
                }
                let direction = sameLength ? up : i >= group.count / 2
                let stem = !sameLength || (up ? i == 0 : i == group.count - 1)
                glyphs.append(Self(event: event, center: CGPoint(x: x + shift, y: y + 100),
                                   stemUp: direction, showStem: stem, accidentalOffset: 12 + CGFloat(column) * 10 + shift))
            }
        }
        return glyphs
    }
}

struct ScoreBar: View {
    let song: MIDIComposition
    let bar: Int
    let width: CGFloat
    let preferFlats: Bool
    var notes: [MIDINote]? = nil
    var selection = Set<UUID>()
    var suppliedGlyphs: [ScoreGlyph]? = nil
    var accent: Color = .blue

    var body: some View {
        let ticks = song.meter.range(ofBar: bar)
        let meter = song.meter.at(ticks.lowerBound)
        let glyphs = suppliedGlyphs ?? ScoreGlyph.arrange(
            events: ScoreMeasure(notes: notes ?? song.current.expandedNotes, ticks: ticks,
                                 meter: meter, preferFlats: preferFlats).events,
            ticks: ticks, width: width, flats: preferFlats)
        Canvas { context, _ in
            let ink = Color.black
            func line(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
                context.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(ink))
            }
            func text(_ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: Color = .black) {
                context.draw(Text(value).font(.system(size: size, weight: .semibold, design: .serif))
                    .foregroundColor(color), at: CGPoint(x: x, y: y))
            }
            for top: CGFloat in [200, 290] {
                for i in 0...4 { line(0, top + CGFloat(i) * 10, width, 0.75) }
                ScoreSymbols.clef(in: &context, x: 6, top: top, bass: top == 290, ink: ink)
                text(String(meter.numerator), 46, top + 10, 22)
                text(String(meter.denominator), 46, top + 30, 22)
            }
            line(0, 200, 1, 131)
            line(width - 1, 200, 1, 131)
            if bar == song.bars - 1 { line(width - 6, 200, 3, 131) }
            text(String(bar + 1), 14, 170, 13)
            if let key = song.key(at: ticks.lowerBound) { text(key.shortName, 50, 170, 13) }
            let beams = ScoreBeams(glyphs: glyphs, meter: meter, ticks: ticks)
            beams.draw(in: &context, ink: ink)
            for glyph in glyphs {
                let event = glyph.event
                let duration = event.dotted ? event.baseDuration * 3 / 2 : event.baseDuration
                let point = glyph.center
                guard let pitch = event.pitch else {
                    ScoreSymbols.rest(in: &context, center: point, duration: duration, ink: ink)
                    if event.triplet { text("3", point.x, point.y - 32, 12) }
                    continue
                }
                let selected = event.id.map(selection.contains) ?? false
                let color = selected ? accent : ink.opacity(event.muted ? 0.35 : 1)
                for ledger in ScoreLayout.ledgerLines(pitch: pitch, preferFlats: preferFlats) {
                    line(point.x - 9, ledger + 100, 18, 0.95)
                }
                if let accidental = event.accidental {
                    text(accidental, point.x - glyph.accidentalOffset, point.y - 1, 17, color)
                }
                ScoreSymbols.note(in: &context, center: point, duration: duration,
                                  stemUp: glyph.stemUp, showStem: glyph.showStem && !beams.contains(glyph), ink: color)
                if event.triplet && !beams.contains(glyph) { text("3", point.x, point.y + (glyph.stemUp ? -48 : 48), 12, color) }
                if event.tiedTo || (event.tiedFrom && event.tick == ticks.lowerBound) {
                    let sign: CGFloat = glyph.stemUp ? 1 : -1
                    func tie(_ a: CGFloat, _ b: CGFloat) {
                        guard b > a else { return }
                        let y = point.y + sign * 7
                        var path = Path()
                        path.move(to: CGPoint(x: a, y: y))
                        path.addQuadCurve(to: CGPoint(x: b, y: y), control: CGPoint(x: (a + b) / 2, y: y + sign * 10))
                        context.stroke(path, with: .color(color), lineWidth: 1.3)
                    }
                    if event.tiedFrom && event.tick == ticks.lowerBound { tie(65, point.x - 3) }
                    if event.tiedTo {
                        let end = event.tick + event.duration
                        tie(point.x + 3, end >= ticks.upperBound ? width - 6 :
                            ScoreLayout.x(tick: end, ticks: ticks, width: width) - 3)
                    }
                }
            }
        }
        .frame(width: width, height: 500)
        .background(Color.white)
    }
}
