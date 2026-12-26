import Foundation

enum SessionBass {
    private struct Attack {
        let tick: Int
        let pitch: Int
        let accent: Int
        let gate: Int
    }

    static func notes(_ part: SessionPart) -> [MIDINote] {
        let span = part.ticks.clamped(to: part.bar)
        guard !span.isEmpty, part.beat > 0 else { return [] }
        let settings = part.settings
        let variation = settings.variation
        let density = settings.complexity
        // Use E1 through D♯2 for the low anchor, leaving headroom for octave jumps.
        let bass = 28 + (part.chord.bass + 8) % 12
        let tones = Set(part.chord.quality.intervals.map {
            ($0 + part.chord.root - part.chord.bass + 12) % 12
        }).filter { $0 > 0 }.sorted()
        let color = bass + (tones.first ?? 12)
        let support = bass + (tones.min { abs($0 - 7) < abs($1 - 7) } ?? 12)
        let high = bass + 12
        let lift = variation & 2 == 0 ? support : high
        let echo = variation & 2 == 0 ? high : color
        let pulseGate: Int
        switch settings.style {
        case .pop: pulseGate = 92
        case .rock: pulseGate = 83
        case .soul: pulseGate = 72
        case .electronic: pulseGate = 56
        }
        let gate = pulseGate - (variation & 4 == 0 ? 0 : 12)
        var attacks = [Attack(tick: span.lowerBound, pitch: bass, accent: 10, gate: gate)]

        // Anchor chord changes exactly, then rejoin the bar grid instead of restarting it.
        let beats = (part.bar.count + part.beat - 1) / part.beat
        for beat in 0..<beats {
            let base = part.bar.lowerBound + beat * part.beat
            let strong = beat.isMultiple(of: 2)
            let answer = (beat + variation % 2).isMultiple(of: 2)
            for slot in 0..<4 {
                let straight = base + slot * part.beat / 4
                guard straight < span.upperBound else { break }
                let tick = part.swung(straight)
                guard span.contains(tick), let last = attacks.last,
                      tick - last.tick >= max(1, part.beat / 8) else { continue }
                func play(_ pitch: Int, _ accent: Int, _ length: Int) {
                    attacks.append(Attack(tick: tick, pitch: pitch, accent: accent, gate: length))
                }

                // A turnaround belongs only to the segment that reaches the barline.
                if part.isFill, span.upperBound == part.bar.upperBound, beat == beats - 1,
                   settings.fills > 0, slot > 0 {
                    let threshold = [0.0, 0.7, 0.35, 0.0][slot]
                    if settings.fills >= threshold {
                        let run = variation & 1 == 0 ? [bass, color, support, high] : [bass, high, support, color]
                        play(run[slot], slot * 3 - 8, 75)
                        continue
                    }
                }

                switch settings.style {
                case .pop:
                    if slot == 0, strong || density >= 0.35 {
                        play(strong || density < 0.65 ? bass : lift, strong ? 5 : 0, gate)
                    } else if slot == 2, density >= (answer ? 0.8 : 0.43) {
                        play(answer ? echo : lift, -7, 74)
                    }
                case .rock:
                    if slot == 0 {
                        play(bass, strong ? 6 : 2, gate)
                    } else if slot == 2, density >= 0.24 {
                        play(answer || density < 0.45 ? bass : lift, -3, gate)
                    } else if slot == 3, !answer, density >= 0.78 {
                        play(support, -9, 60)
                    }
                case .soul:
                    if slot == 0, strong || density >= 0.74 {
                        play(strong ? bass : color, strong ? 4 : -3, gate)
                    } else if slot == 2, !answer, density >= 0.25 {
                        play(lift, -2, 76)
                    } else if slot == 3, answer, density >= 0.35 {
                        play(echo, -6, 68)
                    } else if slot == 1, !answer, density >= 0.86 {
                        play(bass, -22, 36)
                    }
                case .electronic:
                    if slot == 0 {
                        play(bass, strong ? 4 : 0, gate)
                    } else if slot == 2, density >= 0.15 {
                        play(answer ? echo : lift, -4, gate)
                    } else if slot == (answer ? 1 : 3), density >= 0.68 {
                        play(echo, -12, 46)
                    }
                }
            }
        }

        let level = 42 + Int((settings.intensity * 73).rounded())
        return attacks.enumerated().map { index, attack in
            let next = index + 1 < attacks.count ? attacks[index + 1].tick : span.upperBound
            let duration = max(1, (next - attack.tick) * attack.gate / 100)
            return MIDINote(pitch: attack.pitch, startTick: attack.tick, durationTicks: duration,
                            velocity: min(127, max(1, level + attack.accent)))
        }
    }
}
