import SwiftUI

enum StepVoice {
    private static let kit = [36, 38, 37, 39, 42, 46, 44, 41, 45, 48, 49, 51]

    static func pitches(track: MIDITrack, range: Range<Int>) -> [Int] {
        // A step belongs to the page containing its attack, even when muted.
        var used = Set<Int>()
        for note in track.expandedNotes where range.contains(note.startTick) && (0...127).contains(note.pitch) {
            used.insert(note.pitch)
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
