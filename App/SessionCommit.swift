import Foundation

extension MIDIComposition {
    func validPerformance(_ notes: [MIDINote], ticks: Range<Int>) -> Bool {
        guard !notes.isEmpty, !ticks.isEmpty,
              ticks.lowerBound >= 0, ticks.upperBound <= endTick else { return false }
        for note in notes {
            guard ticks.contains(note.startTick), note.durationTicks > 0,
                  note.durationTicks <= ticks.upperBound - note.startTick,
                  (0...127).contains(note.pitch), (1...127).contains(note.velocity) else { return false }
            if let pitch = note.originalPitch, !(0...127).contains(pitch) { return false }
            if let tick = note.originalTick, !(0..<1024 * MIDIMeter.maxBarTicks).contains(tick) { return false }
        }

        return true
    }

    /// Commit a preview in absolute project ticks as an independently editable take.
    @discardableResult
    mutating func addPerformance(_ notes: [MIDINote], role: SessionRole, ticks: Range<Int>) -> Bool {
        guard tracks.count < 65_534, validPerformance(notes, ticks: ticks) else { return false }
        let region = MIDIRegion(startTick: ticks.lowerBound, durationTicks: ticks.count)
        var track = MIDITrack(notes: notes.map { note in
            var copy = note
            copy.id = UUID()
            return copy
        }, regionLayout: [region], solo: soloing)
        switch role {
        case .drums:
            track.name = "Session Drums"
            track.drums = true
        case .bass:
            track.name = "Session Bass"
            track.program = 33
        case .keys:
            track.name = "Session Keys"
        }
        tracks.append(track)
        active = tracks.count - 1
        return true
    }
}
