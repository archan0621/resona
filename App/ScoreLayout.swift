import CoreGraphics

enum ScoreLayout {
    // Natural steps count letter names from MIDI 0 (C−1). Every adjacent
    // letter moves half a staff space, regardless of the number of semitones.
    private static let naturals = [0, 2, 4, 5, 7, 9, 11]
    private static let trebleTop: CGFloat = 100
    private static let bassTop: CGFloat = 190
    private static let spacing: CGFloat = 10
    private static let left: CGFloat = 82
    private static let rightInset: CGFloat = 20

    static func y(pitch: Int, preferFlats: Bool) -> CGFloat {
        let key = min(127, max(0, pitch))
        let note = key % 12
        let letter = preferFlats
            ? naturals.firstIndex { $0 >= note } ?? 6
            : naturals.lastIndex { $0 <= note } ?? 0
        let step = key / 12 * 7 + letter
        // F5 is step 45. A3 is step 33.
        let top = key >= 60 ? trebleTop : bassTop
        let topStep = key >= 60 ? 45 : 33
        return top + CGFloat(topStep - step) * spacing / 2
    }

    static func pitch(y: CGFloat) -> Int {
        // The extra space between the staves has no additional pitches.
        // Split it halfway between middle C and the B immediately below.
        let middleC = trebleTop + 5 * spacing
        let bBelow = bassTop - spacing / 2
        let step: CGFloat
        if y <= (middleC + bBelow) / 2 {
            step = min(74, max(35, 45 + (trebleTop - y) * 2 / spacing))
        } else {
            step = min(34, max(0, 33 + (bassTop - y) * 2 / spacing))
        }
        let index = Int(step.rounded())
        return index / 7 * 12 + naturals[index % 7]
    }

    static func ledgerLines(pitch: Int, preferFlats: Bool) -> [CGFloat] {
        let top = pitch >= 60 ? trebleTop : bassTop
        let bottom = top + 4 * spacing
        let center = y(pitch: pitch, preferFlats: preferFlats)
        if center < top {
            return Array(stride(from: top - spacing, through: center, by: -spacing))
        }
        return Array(stride(from: bottom + spacing, through: center, by: spacing))
    }

    /// Drawing may reach the final barline, but an inserted note must start before it.
    static func x(tick: Int, ticks: Range<Int>, width: CGFloat) -> CGFloat {
        let span = width - left - rightInset
        guard !ticks.isEmpty, span.isFinite, span > 0 else { return left }
        let bounded = min(ticks.upperBound, max(ticks.lowerBound, tick))
        return left + CGFloat(bounded - ticks.lowerBound) / CGFloat(ticks.count) * span
    }

    static func tick(x: CGFloat, ticks: Range<Int>, width: CGFloat, division: Int) -> Int {
        let span = width - left - rightInset
        guard !ticks.isEmpty, span.isFinite, span > 0 else { return ticks.lowerBound }
        let fraction = min(1, max(0, (x - left) / span))
        let step = max(1, division)
        let nearest = Int((fraction * CGFloat(ticks.count) / CGFloat(step)).rounded())
        let last = (ticks.count - 1) / step
        return ticks.lowerBound + min(last, nearest) * step
    }
}
