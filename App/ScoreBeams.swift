import SwiftUI

struct ScoreBeams {
    struct Group {
        let glyphs: [ScoreGlyph]
        let levels: Int
        let stemUp: Bool
        let tips: [CGPoint]
        let triplet: Bool

        init(_ run: [ScoreGlyph]) {
            let first = run[0]
            let last = run[run.count - 1]
            let depth: Int
            switch first.event.baseDuration {
            case 240: depth = 1
            case 120: depth = 2
            case 60: depth = 3
            default: depth = 4
            }
            glyphs = run
            levels = depth
            triplet = first.event.triplet
            let up = run.filter(\.stemUp).count * 2 >= run.count
            stemUp = up

            // Limit the slope, then push the beam clear of every inner notehead.
            let dx = last.center.x - first.center.x
            let rise = max(-7, min(7, (last.center.y - first.center.y) * 0.35))
            let slope = max(-0.25, min(0.25, rise / dx))
            let reach = 32 + CGFloat(max(0, depth - 2)) * 7
            let side: CGFloat = up ? 1 : -1
            var edge = first.center.y
            for glyph in run {
                let y = glyph.center.y - slope * (glyph.center.x - first.center.x)
                edge = up ? min(edge, y) : max(edge, y)
            }
            tips = run.map { glyph in
                CGPoint(x: glyph.center.x + side * 5.55,
                        y: edge - side * reach + slope * (glyph.center.x - first.center.x))
            }
        }

        func draw(in context: inout GraphicsContext, ink: Color) {
            let side: CGFloat = stemUp ? 1 : -1
            for (glyph, tip) in zip(glyphs, tips) {
                let head = glyph.center.y - side
                let stem = CGRect(x: tip.x - 0.65, y: min(head, tip.y), width: 1.3, height: abs(head - tip.y))
                context.fill(Path(stem), with: .color(glyph.event.muted ? ink.opacity(0.35) : ink))
            }
            let color = glyphs.allSatisfy { $0.event.muted } ? ink.opacity(0.35) : ink
            let a = tips[0]
            let b = tips[tips.count - 1]
            var bands = Path()
            for level in 0..<levels {
                let shift = side * CGFloat(level) * 7
                let thickness = side * 4.3
                bands.move(to: CGPoint(x: a.x - 0.65, y: a.y + shift))
                bands.addLine(to: CGPoint(x: b.x + 0.65, y: b.y + shift))
                bands.addLine(to: CGPoint(x: b.x + 0.65, y: b.y + shift + thickness))
                bands.addLine(to: CGPoint(x: a.x - 0.65, y: a.y + shift + thickness))
                bands.closeSubpath()
            }
            context.fill(bands, with: .color(color))
            if triplet {
                let center = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 - side * 9)
                context.draw(Text("3").font(.system(size: 12, weight: .bold, design: .serif)).italic()
                    .foregroundColor(color), at: center)
            }
        }
    }

    private struct Member: Hashable {
        let id: UUID?
        let tick: Int
        let duration: Int
        let pitch: Int?
        let bass: Bool

        init(_ glyph: ScoreGlyph) {
            id = glyph.event.id
            tick = glyph.event.tick
            duration = glyph.event.duration
            pitch = glyph.event.pitch
            bass = glyph.event.bass
        }
    }

    let groups: [Group]
    private let members: Set<Member>

    init(glyphs: [ScoreGlyph], meter: MIDIMeter, ticks: Range<Int>) {
        let signature = meter.at(ticks.lowerBound)
        let compound = signature.numerator > 3 && signature.numerator.isMultiple(of: 3) && signature.denominator >= 8
        let beat = signature.beatTicks * (compound ? 3 : 1)
        var result = [Group]()
        for bass in [false, true] {
            let staff = glyphs.filter { $0.event.bass == bass }.sorted { $0.event.tick < $1.event.tick }
            var covered = ticks.lowerBound
            var run = [ScoreGlyph]()
            func finish() {
                if run.count >= 2 && (!run[0].event.triplet || run.count == 3) {
                    result.append(Group(run))
                }
                run.removeAll(keepingCapacity: true)
            }
            for i in staff.indices {
                let glyph = staff[i]
                let event = glyph.event
                let end = event.tick + event.duration
                let overlaps = event.tick < covered || (i + 1 < staff.count && staff[i + 1].event.tick < end)
                covered = max(covered, end)
                guard !overlaps, glyph.showStem, event.pitch != nil, ticks.contains(event.tick),
                      event.duration > 0, end <= ticks.upperBound, event.baseDuration < MIDIComposition.ticksPerBeat else {
                    finish()
                    continue
                }
                let base = event.baseDuration
                let exact = event.triplet ? base * 2 / 3 : event.dotted ? base * 3 / 2 : base
                let offset = (event.tick - ticks.lowerBound) % beat
                guard event.duration == exact, offset + exact <= beat else {
                    finish()
                    continue
                }
                if let last = run.last, offset == 0 || event.tick != last.event.tick + last.event.duration ||
                    last.event.duration != event.duration || glyph.center.x <= last.center.x {
                    finish()
                }
                run.append(glyph)
                if event.triplet && run.count == 3 { finish() }
            }
            finish()
        }
        groups = result
        members = Set(result.flatMap { $0.glyphs.map(Member.init) })
    }

    func contains(_ glyph: ScoreGlyph) -> Bool {
        // A shared source ID can describe different fragments. Suppress only
        // the exact stem whose rhythmic value was drawn by this beam.
        glyph.showStem && members.contains(Member(glyph))
    }

    func draw(in context: inout GraphicsContext, ink: Color) {
        for group in groups { group.draw(in: &context, ink: ink) }
    }
}
