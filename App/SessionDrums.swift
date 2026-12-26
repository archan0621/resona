import Foundation

enum SessionDrums {
    static func notes(_ part: SessionPart) -> [MIDINote] {
        let span = part.ticks.clamped(to: part.bar)
        guard !span.isEmpty, part.beat > 0, part.settings.valid else { return [] }
        let settings = part.settings
        let density = settings.complexity
        let variation = settings.variation
        let level = 44 + Int((settings.intensity * 66).rounded())
        let beats = (part.bar.count + part.beat - 1) / part.beat
        // The compound pulse is a dotted unit. Keep all three subdivisions audible.
        let compound = part.beat == 720 || part.beat == 360
        let slots = compound ? 6 : 4
        let fill = part.isFill && settings.fills > 0 && span.upperBound == part.bar.upperBound
        var result = [MIDINote]()

        for beat in 0..<beats {
            let start = part.bar.lowerBound + beat * part.beat
            let backbeat = !beat.isMultiple(of: 2)
            let answer = (beat + (variation & 1)).isMultiple(of: 2)
            for slot in 0..<slots {
                let straight = start + slot * part.beat / slots
                guard straight < part.bar.upperBound else { break }
                let tick = part.swung(straight)
                guard span.contains(tick) else { continue }
                let down = slot == 0
                let off = slot == slots - 2
                let pickup = slot == slots - 1
                let pulse = slot.isMultiple(of: 2)
                func hit(_ pitch: Int, _ accent: Int) {
                    let velocity = min(127, max(1, level + accent))
                    let gate = max(1, min(part.beat / 6, span.upperBound - tick))
                    result.append(MIDINote(pitch: pitch, startTick: tick, durationTicks: gate, velocity: velocity))
                }

                // Keep the downbeat, then trade the last cymbal strokes for a turnaround.
                if fill, beat == beats - 1, !down,
                   pickup || (settings.fills >= 0.35 && pulse) || settings.fills >= 0.7 {
                    let kit: [Int]
                    switch settings.style {
                    case .pop: kit = [38, 48, 45, 41]
                    case .rock: kit = [48, 45, 41, 38]
                    case .soul: kit = [37, 38, 37, 38]
                    case .electronic: kit = [38, 38, 39, 38]
                    }
                    let index = slot * kit.count / slots
                    hit(kit[variation & 4 == 0 ? index : kit.count - 1 - index], -15 + slot * 26 / slots)
                    continue
                }

                let focus = (beat + (variation >> 1)) % 4 == 3
                let open = off && focus
                let weight = down ? (backbeat ? -22 : -14) : pulse ? -28 : -36
                let accent = weight + (focus ? 9 : 0) + (answer ? 3 : 0)
                switch settings.style {
                case .pop:
                    if down { hit(backbeat ? 38 : 36, beat == 0 ? 13 : 7) }
                    if off && answer && density >= 0.42 { hit(36, -4) }
                    if pickup && !answer && density >= 0.8 { hit(38, -32) }
                    if down || (pulse && density >= 0.2) || (density >= 0.87 && answer) {
                        hit(open && density >= 0.42 ? 46 : 42, accent)
                    }
                case .rock:
                    if down { hit(backbeat ? 38 : 36, backbeat ? 14 : 11) }
                    if (off && answer && density >= 0.15) || (pickup && !answer && density >= 0.63) { hit(36, 1) }
                    if beat == 0 && down {
                        hit(49, 3)
                    } else if pulse || (pickup && density >= 0.82) {
                        hit(open ? 46 : (variation & 4 == 0 ? 42 : 51), accent + 9)
                    }
                case .soul:
                    if down { hit(backbeat ? 37 : 36, backbeat ? 2 : 9) }
                    if off && !answer && density >= 0.18 { hit(36, -5) }
                    if pickup && answer && density >= 0.37 { hit(38, -33) }
                    if slot == 1 && !answer && density >= 0.72 { hit(38, -38) }
                    if pulse || (answer && density >= 0.45) || density >= 0.88 {
                        hit(open && density >= 0.48 ? 46 : 42, accent + (off ? 11 : -2))
                    }
                case .electronic:
                    if down {
                        hit(36, 12)
                        if backbeat { hit(39, 6) }
                    }
                    if off {
                        hit(46, accent + 17)
                    } else if (pulse && density >= 0.3) || (density >= 0.68 && answer) {
                        hit(42, accent)
                    }
                    if pickup && !answer && density >= 0.45 { hit(36, -6) }
                }
            }
        }
        // Swing can move a stroke close to the next one. End its gate before
        // that key is struck again, without cutting simultaneous kit voices.
        result.sort { ($0.startTick, $0.pitch) < ($1.startTick, $1.pitch) }
        var next = [Int: Int]()
        for i in result.indices.reversed() {
            let note = result[i]
            if let end = next[note.pitch] {
                if end == note.startTick {
                    result.remove(at: i)
                    continue
                }
                result[i].durationTicks = min(note.durationTicks, end - note.startTick)
            }
            next[note.pitch] = note.startTick
        }
        return result
    }
}
