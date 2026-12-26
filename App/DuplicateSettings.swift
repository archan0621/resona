import Foundation

extension MIDIComposition {
    /// Insert a blank instrument track immediately below its source.
    @discardableResult
    mutating func duplicateTrackSettings(_ index: Int) -> Bool {
        guard tracks.indices.contains(index), tracks.count < 65_534 else { return false }
        let source = tracks[index]
        // A nil layout displays an implicit one-bar region. An empty layout
        // stays blank until the first recorded or drawn note creates a region.
        let track = MIDITrack(
            name: source.name, trackColor: source.trackColor, regionLayout: [],
            program: source.program, drums: source.drums, variation: source.variation,
            customPatch: source.customPatch, muted: source.muted, solo: source.solo,
            volume: source.volume, pan: source.pan, equalizer: source.equalizer,
            sourceChannel: source.sourceChannel, gridMeter: source.gridMeter
        )
        tracks.insert(track, at: index + 1)
        active = index + 1
        return true
    }
}
