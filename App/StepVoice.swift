import SwiftUI

enum StepVoice {
    private static let kit = [36, 38, 37, 39, 42, 46, 44, 41, 45, 48, 49, 51]

    // Visit visible attacks once for both the pitch list and the grid. Repeats
    // retain their source note here because the grid only needs the attack tick.
    static func pitches(track: MIDITrack, range: Range<Int>,
                        attack: (MIDINote, Int) -> Void = { _, _ in }) -> [Int] {
        let loops = track.loopedRegions.filter { $0.ticks.overlaps(range) }
        var used = Set<Int>()
        for note in track.notes where note.startTick < range.upperBound && (0...127).contains(note.pitch) {
            let onset = note.startTick
            if range.contains(onset) {
                used.insert(note.pitch)
                attack(note, onset)
            }
            // Notes can be unsorted. Regions are ordered and disjoint.
            var low = 0
            var high = loops.count
            while low < high {
                let mid = (low + high) / 2
                if loops[mid].endTick <= onset { low = mid + 1 } else { high = mid }
            }
            guard low < loops.count else { continue }
            let loop = loops[low]
            guard (loop.startTick..<loop.sourceEnd).contains(onset) else { continue }
            let period = loop.sourceLength
            let first = max(1, (range.lowerBound - onset + period - 1) / period)
            let end = min(range.upperBound, loop.endTick)
            var tick = onset + first * period
            while tick < end {
                used.insert(note.pitch)
                attack(note, tick)
                tick += period
            }
        }
        if track.drums {
            return kit + used.subtracting(kit).sorted()
        }

        // Count distinct pitches, so a repeated bass note cannot displace a
        // chord. Prefer the octave nearest middle C when counts tie.
        var counts = Array(repeating: 0, count: 11)
        for pitch in used { counts[pitch / 12] += 1 }
        var octave = 5
        for index in counts.indices {
            if counts[index] > counts[octave] ||
                (counts[index] == counts[octave] && abs(index - 5) < abs(octave - 5)) {
                octave = index
            }
        }
        let bottom = min(116, octave * 12)
        used.formUnion(bottom..<(bottom + 12))
        return used.sorted(by: >)
    }

    static func name(pitch: Int, drums: Bool) -> String {
        guard (0...127).contains(pitch) else { return "—" }
        if drums, let voice = MIDIPitchSplit.drumName(pitch) { return voice }
        return MIDINote.name(pitch)
    }

    static func symbol(pitch: Int, drums: Bool) -> String {
        appearance(pitch, drums: drums).symbol
    }

    static func color(pitch: Int, drums: Bool) -> Color {
        appearance(pitch, drums: drums).color
    }

    private static func appearance(_ pitch: Int, drums: Bool) -> (symbol: String, color: Color) {
        if !drums {
            switch pitch % 12 {
            case 0: return ("pianokeys", .mint)
            case 1, 3, 6, 8, 10: return ("music.note", .indigo)
            default: return ("music.note", .cyan)
            }
        }
        switch pitch {
        case 35, 36: return ("circle.inset.filled", .orange)
        case 37: return ("line.diagonal", .red)
        case 38, 40: return ("circle.grid.3x3.fill", .pink)
        case 39: return ("hands.clap.fill", .pink)
        case 42, 44: return ("xmark", .yellow)
        case 46: return ("xmark.circle", .yellow)
        case 41, 43, 45, 47, 48, 50: return ("circle.fill", .teal)
        case 49, 51...53, 55, 57, 59: return ("sun.max.fill", .mint)
        default: return ("waveform", .purple)
        }
    }
}
