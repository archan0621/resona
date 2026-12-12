import Accelerate
import AVFoundation
import os

struct StereoPeak: Equatable, Sendable {
    var left: Float = 0
    var right: Float = 0

    init() {}

    init(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let last = min(1, Int(buffer.format.channelCount) - 1)
        vDSP_maxmgv(channels[0], vDSP_Stride(buffer.stride), &left, vDSP_Length(buffer.frameLength))
        vDSP_maxmgv(channels[last], vDSP_Stride(buffer.stride), &right, vDSP_Length(buffer.frameLength))
    }

    mutating func combine(_ next: Self, decay: Float = 1) {
        left = max(left * decay, next.left)
        right = max(right * decay, next.right)
    }
}

private final class PeakReader: Sendable {
    private let pending = OSAllocatedUnfairLock(initialState: StereoPeak())

    let spectrum = OSAllocatedUnfairLock<SpectrumCapture?>(initialState: nil)

    func attach(_ node: AVAudioNode) {
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { [pending, spectrum] buffer, _ in
            _ = spectrum.withLockIfAvailableUnchecked { $0?.append(buffer) }
            let new = StereoPeak(buffer)
            _ = pending.withLockIfAvailable { $0.combine(new) }
        }
    }

    func consume() -> StereoPeak {
        pending.withLock {
            let result = $0
            $0 = StereoPeak()
            return result
        }
    }
}

/// Each channel sums all its regions after their gain and pan, before the output fader.
final class MixerLevels {
    private var buses = [UUID: EqualizerBus]()
    private var stereo: EqualizerBus?
    private let offline: Bool

    init(offline: Bool = false) { self.offline = offline }
    private var readers = [UUID: PeakReader]()
    private let output = PeakReader()
    private(set) var tracks = [UUID: StereoPeak]()
    private(set) var master = StereoPeak()

    func destination(_ id: UUID, in engine: AVAudioEngine) -> AVAudioMixerNode {
        if let bus = buses[id] { return bus.input }
        let format = offline ? AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2) : nil
        let masterBus = stereo ?? EqualizerBus(engine: engine, output: engine.mainMixerNode, format: format)
        stereo = masterBus
        let bus = EqualizerBus(engine: engine, output: masterBus.input, format: format)
        buses[id] = bus
        if !offline {
            let reader = PeakReader()
            reader.attach(bus.unit)
            readers[id] = reader
        }
        return bus.input
    }

    private var analysis: (target: EQTarget, position: SpectrumPosition, capture: SpectrumCapture)?
    private var tappedNode: AVAudioNode?

    func analyze(_ target: EQTarget, at position: SpectrumPosition) -> SpectrumCapture? {
        guard !offline else { return nil }
        if let analysis, analysis.target == target, analysis.position == position { return analysis.capture }
        stopAnalysis()
        let bus: EqualizerBus?
        switch target {
        case .track(let id): bus = buses[id]
        case .output: bus = stereo
        }
        guard let bus else { return nil }
        let capture = SpectrumCapture()
        if case .track(let id) = target, position == .post, let reader = readers[id] {
            // A node supports one tap, so use the existing channel meter for post-EQ samples.
            reader.spectrum.withLock { $0 = capture }
        } else {
            let node: AVAudioNode = position == .pre ? bus.input : bus.unit
            node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in capture.append(buffer) }
            tappedNode = node
        }
        analysis = (target, position, capture)
        return capture
    }

    func stopAnalysis() {
        if let analysis, case .track(let id) = analysis.target {
            readers[id]?.spectrum.withLock { $0 = nil }
        }
        tappedNode?.removeTap(onBus: 0)
        tappedNode = nil
        analysis = nil
    }

    func remove(_ id: UUID, from engine: AVAudioEngine) {
        guard let bus = buses.removeValue(forKey: id) else { return }
        if analysis?.target == .track(id) { stopAnalysis() }
        if readers.removeValue(forKey: id) != nil { bus.unit.removeTap(onBus: 0) }
        tracks[id] = nil
        engine.detach(bus.input)
        engine.detach(bus.unit)
    }

    func apply(_ song: MIDIComposition) {
        stereo?.update(song.outputEQ)
        for track in song.tracks { buses[track.id]?.update(track.equalizer) }
        for stem in song.stems { buses[stem.id]?.update(stem.equalizer) }
    }

    func apply(_ mix: InstrumentMix, to id: UUID) {
        stereo?.update(mix.outputEQ)
        buses[id]?.update(mix.equalizer)
    }

    func monitor(_ engine: AVAudioEngine) {
        output.attach(engine.mainMixerNode)
    }

    func update() {
        for (id, reader) in readers {
            tracks[id, default: StereoPeak()].combine(reader.consume(), decay: 0.82)
        }
        master.combine(output.consume(), decay: 0.82)
    }
}
