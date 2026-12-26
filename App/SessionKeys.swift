import Foundation

enum SessionKeys {
    private enum Touch {
        case full, chord, pair, single, fill
    }

    static func notes(_ part: SessionPart) -> [MIDINote] {
        let span = part.ticks.clamped(to: part.bar)
        guard !span.isEmpty, part.beat > 0, part.settings.valid,
              (0..<12).contains(part.chord.root), (0..<12).contains(part.chord.bass) else { return [] }
        let settings = part.settings
        let variation = settings.variation
        let chord = part.chord

        // Keep the left hand on the written bass, even for slash chords.
        // Choosing the right hand's lower boundary gives compact inversions
        // without changing the pitch classes or dropping chord extensions.
        let bass = 43 + (chord.bass + 5) % 12
        let floor = 56 + variation
        let hand = chord.quality.intervals.map { interval in
            floor + (chord.root + interval + 72 - floor) % 12
        }.sorted()
        guard hand.count >= 2, let top = hand.last else { return [] }
        let voices = [bass] + hand

        // Attack every chord change exactly once, then follow the bar's pulse.
        // A mid-beat chord change must not shift all subsequent offbeats.
        var hits: [(tick: Int, slot: Int, touch: Touch)] = [(span.lowerBound, 0, .full)]
        let division = max(1, part.beat / 4)
        let fillStart = part.bar.upperBound - part.beat
        for (slot, tick) in stride(from: part.bar.lowerBound, to: span.upperBound, by: division).enumerated() {
            let onset = part.swung(tick)
            guard span.contains(onset), onset - hits[hits.count - 1].tick >= max(1, division / 2) else { continue }
            let fill = part.isFill && span.upperBound == part.bar.upperBound &&
                settings.fills > 0 && tick >= fillStart &&
                (settings.fills >= 0.5 || slot.isMultiple(of: 2))
            if let touch = fill ? Touch.fill : rhythm(slot, settings) {
                hits.append((onset, slot, touch))
            }
        }

        let strength = 39 + Int((settings.intensity * 65).rounded())
        var notes = [MIDINote]()
        for (index, hit) in hits.enumerated() {
            let stop = index + 1 < hits.count ? hits[index + 1].tick : span.upperBound
            let space = stop - hit.tick
            let tones: [Int]
            let accent: Int
            let gate: Int
            switch hit.touch {
            case .full:
                tones = voices
                accent = 11
                gate = settings.style == .pop ? space : min(space, part.beat)
            case .chord:
                tones = hand
                accent = hit.slot.isMultiple(of: 4) ? 6 : -2
                gate = settings.style == .soul ? min(space, division) : space * 4 / 5
            case .pair:
                let low = (variation + hit.slot / 4) % (hand.count - 1)
                tones = [hand[low], top]
                accent = -4
                gate = min(space, division * 2) * 3 / 4
            case .single:
                tones = [hand[(hit.slot + variation) % hand.count]]
                accent = -10
                gate = min(space, division * 2) * 3 / 4
            case .fill:
                let step = (hit.slot + variation) % hand.count
                let key = variation.isMultiple(of: 2) ? step : hand.count - 1 - step
                tones = [hand[key] + (hit.slot % 4 >= 2 ? 12 : 0)]
                accent = Int(settings.fills * 8) + hit.slot % 4 * 2 - 5
                gate = space * 7 / 8
            }
            let lead = hand[(variation + index / 2) % hand.count]
            for pitch in tones {
                let weight = pitch == bass ? -8 : (pitch == lead ? 5 : 0)
                let velocity = min(127, max(1, strength + accent + weight))
                notes.append(MIDINote(pitch: pitch, startTick: hit.tick,
                                      durationTicks: max(1, min(space, gate)), velocity: velocity))
            }
        }
        return notes
    }

    private static func rhythm(_ slot: Int, _ settings: SessionSettings) -> Touch? {
        let beat = slot / 4
        let phase = slot % 4
        let busy = settings.complexity
        let alternate = (beat + settings.variation).isMultiple(of: 2)
        switch settings.style {
        case .pop:
            if phase == 0 && beat.isMultiple(of: 2) { return .full }
            if phase == 2 && busy >= (alternate ? 0.25 : 0.55) { return .pair }
            if phase == 3 && !alternate && busy >= 0.8 { return .single }
        case .rock:
            if phase == 0 { return beat.isMultiple(of: 2) ? .full : .chord }
            if phase == 2 && busy >= (alternate ? 0.35 : 0.65) { return .pair }
            if phase == 3 && alternate && busy >= 0.85 { return .single }
        case .soul:
            if phase == 2 && (alternate || busy >= 0.45) { return .chord }
            if phase == 3 && !alternate && busy >= 0.3 { return .pair }
            if phase == 1 && alternate && busy >= 0.7 { return .single }
        case .electronic:
            if phase == 2 { return .chord }
            if phase == 0 && busy >= 0.25 { return .pair }
            if busy >= (alternate ? 0.55 : 0.8) { return .single }
        }
        return nil
    }
}
