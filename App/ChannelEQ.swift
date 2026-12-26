import AVFoundation

enum EQTarget: Hashable {
    case track(UUID), output
}

struct ChannelEQ: Codable, Equatable, Sendable {
    struct Band: Codable, Equatable, Sendable {
        var frequency: Double
        var gain: Double = 0
        var width: Double = 1
        var enabled = true
    }

    enum Kind: Int, CaseIterable {
        case highPass, lowShelf, lowMid, mid, highMid, presence, highShelf, lowPass

        var filter: AVAudioUnitEQFilterType {
            switch self {
            case .highPass: .highPass
            case .lowPass: .lowPass
            case .lowShelf: .lowShelf
            case .highShelf: .highShelf
            default: .parametric
            }
        }
        var isCut: Bool { self == .highPass || self == .lowPass }
        var name: String {
            switch self {
            case .highPass: "Low Cut"
            case .lowShelf: "Low Shelf"
            case .lowMid: "Low Mid"
            case .mid: "Mid"
            case .highMid: "High Mid"
            case .presence: "Presence"
            case .highShelf: "High Shelf"
            case .lowPass: "High Cut"
            }
        }
    }

    var effects: ChannelEffects?
    var audioUnit: HostedEffect?
    var hasEffects: Bool { effects != nil || audioUnit != nil }

    func replacingCurve(with curve: ChannelEQ = ChannelEQ()) -> ChannelEQ {
        var result = curve
        result.effects = effects
        result.audioUnit = audioUnit
        return result
    }

    var bypassed = false
    var gain: Double = 0
    var bands = [
        Band(frequency: 30, enabled: false), Band(frequency: 80),
        Band(frequency: 250), Band(frequency: 500), Band(frequency: 1000),
        Band(frequency: 3000), Band(frequency: 7500), Band(frequency: 16000, enabled: false)
    ]

    var valid: Bool {
        effects?.valid != false && audioUnit?.valid != false &&
        bands.count == Kind.allCases.count && (-18...18).contains(gain) && bands.allSatisfy {
            (20...20000).contains($0.frequency) && (-18...18).contains($0.gain) && (0.05...5).contains($0.width)
        }
    }

    var active: Bool {
        !bypassed && valid && (gain != 0 || Kind.allCases.contains {
            let band = bands[$0.rawValue]
            return band.enabled && ($0.isCut || band.gain != 0)
        })
    }

    func apply(to unit: AVAudioUnitEQ) {
        guard valid else { unit.bypass = true; return }
        let ceiling = min(20000, max(20, unit.outputFormat(forBus: 0).sampleRate * 0.49))
        for (kind, control) in zip(Kind.allCases, unit.bands) {
            let band = bands[kind.rawValue]
            control.filterType = kind.filter
            control.frequency = Float(min(ceiling, band.frequency))
            if kind.filter == .parametric { control.bandwidth = Float(band.width) }
            if !kind.isCut { control.gain = Float(band.gain) }
            control.bypass = !band.enabled
        }
        unit.globalGain = Float(gain)
        unit.bypass = !active
    }
}

final class EqualizerBus {
    let input = AVAudioMixerNode()
    let unit = AVAudioUnitEQ(numberOfBands: ChannelEQ.Kind.allCases.count)
    let ambience = ChannelAmbience()
    let insert: HostedInsert
    private var applied: ChannelEQ?

    init(engine: AVAudioEngine, output: AVAudioMixerNode, format: AVAudioFormat?) {
        // A second unconnected mixer leaves newly added live sources pending.
        insert = HostedInsert(engine: engine, output: output, format: format, input: ambience.reverb)
        engine.attach(input)
        engine.attach(unit)
        engine.attach(ambience.delay)
        // Build from the running mixer's sink so every new node has a path to output.
        engine.connect(ambience.delay, to: ambience.reverb, format: format)
        engine.connect(unit, to: ambience.delay, format: format)
        engine.connect(input, to: unit, format: format)
        unit.bypass = true
    }

    func update(_ value: ChannelEQ?) {
        guard value != applied else { return }
        if value?.effects != applied?.effects { ambience.update(value?.effects) }
        if value?.audioUnit != applied?.audioUnit { insert.update(value?.audioUnit) }
        let next = value ?? ChannelEQ()
        if next != next.replacingCurve(with: applied ?? ChannelEQ()) { next.apply(to: unit) }
        applied = value
    }
}

/// Query an independent filter at the WAV sample rate so the graph also works while stopped.
@MainActor
final class EQResponse {
    static let shared = EQResponse()
    private let unit = AVAudioUnitEQ(numberOfBands: ChannelEQ.Kind.allCases.count)

    private init() {
        try? unit.auAudioUnit.allocateRenderResources()
    }

    func measure(_ setting: ChannelEQ, frequencies: [Double]) -> [Double] {
        guard setting.valid, frequencies.count <= Int(kNumberOfResponseFrequencies) else { return [] }
        var active = setting
        active.bypassed = false
        active.apply(to: unit)
        var bins = Array(repeating: AudioUnitFrequencyResponseBin(mFrequency: -1, mMagnitude: 0),
                         count: Int(kNumberOfResponseFrequencies))
        for (index, hz) in frequencies.enumerated() { bins[index].mFrequency = hz }
        func read(_ audioUnit: AudioUnit) -> OSStatus {
            var bytes = UInt32(MemoryLayout<AudioUnitFrequencyResponseBin>.stride * bins.count)
            return AudioUnitGetProperty(audioUnit, kAudioUnitProperty_FrequencyResponse,
                                        kAudioUnitScope_Global, 0, &bins, &bytes)
        }
        let status: OSStatus
        if #available(macOS 27, *) {
            status = unit.withAudioUnit { read($0) }
        } else {
            status = read(unit.audioUnit)
        }
        guard status == noErr else { return [] }
        return bins.prefix(frequencies.count).map { $0.mMagnitude }
    }
}
