import Foundation

enum SessionRole: String, CaseIterable, Codable, Sendable {
    case drums = "Drummer", bass = "Bass Player", keys = "Keyboard Player"
}
enum SessionStyle: String, CaseIterable, Codable, Sendable {
    case pop = "Pop", rock = "Rock", soul = "Soul", electronic = "Electronic"
}

struct SessionSettings: Codable, Equatable, Sendable {
    var intensity = 0.65
    var complexity = 0.5
    var fills = 0.5
    var swing = 0.0
    var variation = 0
    var style = SessionStyle.pop
    var role = SessionRole.drums
    var valid: Bool {
        [intensity, complexity, fills, swing].allSatisfy { (0...1).contains($0) } && (0...7).contains(variation)
    }
}

struct SessionPart {
    let ticks: Range<Int>
    let bar: Range<Int>
    let beat: Int
    let chord: MIDIChord
    let settings: SessionSettings
    let isFill: Bool

    func swung(_ tick: Int) -> Int {
        guard beat > 0, tick >= bar.lowerBound else { return tick }
        let offset = (tick - bar.lowerBound) % beat
        let distance = min(offset, beat - offset)
        return tick + Int((Double(distance) * settings.swing / 3).rounded())
    }
}

struct SessionArrangement: Equatable {
    let ticks: Range<Int>
    let meter: MIDIMeter
    let chords: [ChordBlock]
    let settings: SessionSettings

    func generate() -> [MIDINote] {
        guard settings.valid, !ticks.isEmpty, ticks.lowerBound >= 0, ticks.upperBound <= meter.tick(atBar: 1024) else { return [] }
        let first = meter.bar(at: ticks.lowerBound)
        let last = meter.bar(at: ticks.upperBound - 1)
        var cursor = 0
        var notes: [MIDINote] = []
        for n in first...last {
            let bar = meter.range(ofBar: n)
            let span = bar.clamped(to: ticks)
            let signature = meter.at(bar.lowerBound)
            let compound = signature.denominator == 8 && signature.numerator >= 6 && signature.numerator % 3 == 0
            let beat = signature.beatTicks * (compound ? 3 : 1)
            let period = settings.fills >= 0.9 ? 1 : settings.fills >= 0.65 ? 2 : settings.fills >= 0.3 ? 4 : 8
            let fill = settings.fills > 0 && (n == last || (n - first + 1) % period == 0)
            if settings.role == .drums {
                let part = SessionPart(ticks: span, bar: bar, beat: beat,
                                       chord: MIDIChord(root: 0, quality: .major, bass: 0), settings: settings, isFill: fill)
                notes += SessionDrums.notes(part)
            } else {
                while cursor < chords.count && chords[cursor].endTick <= span.lowerBound { cursor += 1 }
                for block in chords[cursor...] {
                    if block.startTick >= span.upperBound { break }
                    let segment = block.ticks.clamped(to: span)
                    guard !segment.isEmpty else { continue }
                    let part = SessionPart(ticks: segment, bar: bar, beat: beat, chord: block.chord,
                                           settings: settings, isFill: fill && segment.upperBound == bar.upperBound)
                    notes += settings.role == .keys ? SessionKeys.notes(part) : SessionBass.notes(part)
                }
            }
        }
        return notes
    }
}

extension MIDIComposition {
    mutating func commitSession(_ arrangement: SessionArrangement, notes: [MIDINote], replace: Bool) -> Bool {
        let recipe = arrangement.settings
        guard recipe.valid, arrangement.meter == meter, arrangement.chords == chords else { return false }
        if replace {
            guard current.session?.role == recipe.role, current.regions.count == 1,
                  current.regions.first?.ticks == arrangement.ticks,
                  validPerformance(notes, ticks: arrangement.ticks),
                  Set(notes.map(\.id)).count == notes.count else { return false }
            var track = current
            track.notes = notes
            track.session = recipe
            current = track
        } else {
            guard addPerformance(notes, role: recipe.role, ticks: arrangement.ticks) else { return false }
            current.session = recipe
        }
        return true
    }
}

extension MIDITrack {
    mutating func followSessionChords(from old: [ChordBlock], to new: [ChordBlock]) {
        guard let recipe = session, recipe.valid, recipe.role != .drums,
              let layout = regionLayout, layout.count == 1, layout[0].loopPeriod == nil else { return }
        let range = layout[0].ticks
        let before = old.filter { $0.ticks.overlaps(range) }
        let after = new.filter { $0.ticks.overlaps(range) }
        guard before != after else { return }
        func render(_ blocks: [ChordBlock]) -> [MIDINote] {
            SessionArrangement(ticks: range, meter: meter, chords: blocks, settings: recipe).generate()
        }
        func matches(_ generated: [MIDINote]) -> Bool {
            notes.elementsEqual(generated) { existing, proposed in
                var candidate = proposed
                candidate.id = existing.id
                return candidate == existing
            }
        }
        // A restored project can contain a performance made by a different generator.
        // Retain its exact notes if the original take cannot be reproduced.
        guard matches(render(before)) else { session = nil; return }
        let next = render(after)
        guard !matches(next) else { return }
        notes = next
        session = recipe
    }
}
