import Foundation

enum MIDIPitchSplit {
    case individual
    case drumFamilies
    case keyboard(at: Int)

    enum Failure: LocalizedError {
        case noTrack, notDrums, invalidPitch, onePart, missingHand(Int), trackLimit, loopLimit

        var errorDescription: String? {
            switch self {
            case .noTrack: "Choose a MIDI track to split."
            case .notDrums: "Choose a drum track to separate its kit."
            case .invalidPitch: "Choose a valid MIDI pitch."
            case .onePart: "The track needs at least two different parts to split."
            case .missingHand(let pitch): "Add notes both below and at or above \(MIDINote.name(pitch))."
            case .trackLimit: "Splitting this track would exceed the MIDI track limit."
            case .loopLimit: "Splitting would create too many repeated events. Shorten the loops first."
            }
        }
    }

    private static let drums = [
        "Acoustic Kick", "Kick", "Side Stick", "Snare", "Clap", "Electric Snare",
        "Low Floor Tom", "Closed Hi-Hat", "High Floor Tom", "Pedal Hi-Hat", "Low Tom",
        "Open Hi-Hat", "Low Mid Tom", "High Mid Tom", "Crash 1", "High Tom", "Ride 1",
        "China", "Ride Bell", "Tambourine", "Splash", "Cowbell", "Crash 2", "Vibraslap",
        "Ride 2", "High Bongo", "Low Bongo", "Muted High Conga", "Open High Conga",
        "Low Conga", "High Timbale", "Low Timbale", "High Agogo", "Low Agogo",
        "Cabasa", "Maracas", "Short Whistle", "Long Whistle", "Short Guiro", "Long Guiro",
        "Claves", "High Wood Block", "Low Wood Block", "Muted Cuica", "Open Cuica",
        "Muted Triangle", "Open Triangle"
    ]
    private static let families = ["Kick", "Snares & Claps", "Hi-Hats", "Toms", "Cymbals", "Percussion"]

    static func drumName(_ pitch: Int) -> String? {
        guard (35...81).contains(pitch) else { return nil }
        return drums[pitch - 35]
    }

    private func group(_ note: MIDINote) -> Int {
        switch self {
        case .individual: return note.pitch
        case .keyboard(let at): return note.pitch < at ? 0 : 1
        case .drumFamilies:
            switch note.pitch {
            case 35, 36: return 0
            case 37...40: return 1
            case 42, 44, 46: return 2
            case 41, 43, 45, 47, 48, 50: return 3
            case 49, 51...53, 55, 57, 59: return 4
            default: return 5
            }
        }
    }

    private func label(_ key: Int, drums: Bool) -> String {
        switch self {
        case .drumFamilies: return Self.families[key]
        case .keyboard(let at):
            return (key == 0 ? "Below " : "From ") + MIDINote.name(at)
        case .individual:
            let pitch = MIDINote.name(key)
            guard drums, let voice = Self.drumName(key) else { return pitch }
            return voice + " (" + pitch + ")"
        }
    }

    fileprivate func split(_ source: MIDITrack, remaining: Int) throws -> [MIDITrack] {
        if case .drumFamilies = self, !source.drums { throw Failure.notDrums }
        if case .keyboard(let at) = self, !(1...127).contains(at) { throw Failure.invalidPitch }
        guard source.notes.allSatisfy({ (0...127).contains($0.pitch) }) else { throw Failure.invalidPitch }
        let groups = Dictionary(grouping: source.notes, by: group)
        guard groups.count > 1 else {
            if case .keyboard(let at) = self { throw Failure.missingHand(at) }
            throw Failure.onePart
        }
        guard groups.count <= remaining else { throw Failure.trackLimit }

        // Every voice keeps identical control, mute and loop boundaries, including
        // empty bars whose controller changes may affect the following phrase.
        let layout = source.regions
        return groups.sorted { $0.key < $1.key }.enumerated().map { offset, group in
            var track = source
            track.accompaniment = nil
            if offset != 0 { track.id = UUID() }
            track.regionBars = nil
            track.regionLayout = offset == 0 ? layout : layout.map { original in
                var region = original
                region.id = UUID()
                return region
            }
            track.notes = group.value
            let suffix = " · " + label(group.key, drums: source.drums)
            track.rename(String(source.title.prefix(128 - suffix.count)) + suffix)
            return track
        }
    }
}

extension MIDIComposition {
    @discardableResult
    mutating func splitPitches(track index: Int, by mode: MIDIPitchSplit) throws -> Set<RegionKey> {
        guard tracks.indices.contains(index) else { throw MIDIPitchSplit.Failure.noTrack }
        let parts = try mode.split(tracks[index], remaining: 65535 - tracks.count)
        var candidate = self
        candidate.tracks.replaceSubrange(index...index, with: parts)
        candidate.active = index
        guard candidate.hasSafeLoopExpansion else { throw MIDIPitchSplit.Failure.loopLimit }
        self = candidate
        return Set(parts.flatMap { track in
            track.regions.map { RegionKey(track: track.id, region: $0.id) }
        })
    }
}
