import Foundation

/// The render chosen for export stays intact while auditioning the dry signal or a blind pair.
struct MasterComparison {
    private(set) var master: FactoryPreset = .balance
    private(set) var listening: AuditionTrack = .original
    private(set) var reference: AuditionTrack = .original
    private(set) var blind: Pair?
    private(set) var revealed: Pair?
    var matchLoudness = true

    struct Pair {
        let a: AuditionTrack
        let b: AuditionTrack
    }

    mutating func choose(_ preset: FactoryPreset) {
        guard blind == nil else { return }
        if preset != .switchTest {
            if reference == .preset(preset) { reference = .preset(master) }
            master = preset
        }
        listening = .preset(preset)
        revealed = nil
    }

    mutating func original() {
        guard blind == nil else { return }
        listening = .original
        revealed = nil
    }

    mutating func setReference(_ track: AuditionTrack) {
        guard blind == nil, track != .preset(master), track != .preset(.switchTest) else { return }
        reference = track
        revealed = nil
    }

    mutating func startBlind(reverse: Bool = .random()) {
        guard blind == nil else { return }
        let target = AuditionTrack.preset(master)
        let pair = reverse ? Pair(a: target, b: reference) : Pair(a: reference, b: target)
        revealed = nil
        blind = pair
        listening = pair.a
    }

    mutating func listenToB(_ useB: Bool) {
        if let blind { listening = useB ? blind.b : blind.a }
        else if useB { choose(master) }
        else { original() }
    }

    mutating func dismissReveal() { revealed = nil }

    mutating func reveal() {
        guard let pair = blind else { return }
        blind = nil
        if case .preset(let preset) = listening { choose(preset) }
        revealed = pair
    }

    /// Use a common attenuation-only reference across all musical presets.
    /// Instant switching then never changes the gain of a track already being monitored.
    func level(original: Double, loudness: [FactoryPreset: Double], sourceTruePeak: Double = .nan) -> Float {
        // Float bounces can exceed full scale. Leave 1 dB of headroom for
        // those sources without changing the level of an unmatched master.
        let dryTrim = sourceTruePeak.isFinite && sourceTruePeak > 0 ? -1 - sourceTruePeak : 0
        guard matchLoudness || blind != nil, original.isFinite else {
            return listening == .original ? Float(pow(10, dryTrim / 20)) : 1
        }
        let target = FactoryPreset.masteringPresets.compactMap { loudness[$0] }
            .filter(\.isFinite).reduce(original + dryTrim, min)
        let current: Double
        switch listening {
        case .original: current = original
        case .preset(let preset): current = loudness[preset] ?? target
        }
        guard current.isFinite else { return 1 }
        return Float(pow(10, min(0, target - current) / 20))
    }
}

extension AuditionTrack {
    var title: String {
        switch self {
        case .original: "Original"
        case .preset(let preset): preset.title
        }
    }
}
