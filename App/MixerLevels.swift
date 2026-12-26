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

/// The tap reports the start of a buffer, not the frame where the attack occurred.
struct MixerOnset: Sendable {
    private let time: AVAudioTime
    private let offset: TimeInterval

    init?(_ buffer: AVAudioPCMBuffer, time: AVAudioTime, threshold: Float) {
        guard let samples = buffer.floatChannelData?[0], buffer.format.sampleRate > 0 else { return nil }
        let stride = buffer.stride
        guard let frame = (0..<Int(buffer.frameLength)).first(where: {
            abs(samples[$0 * stride]) > threshold
        }) else { return nil }
        self.time = time
        offset = Double(frame) / buffer.format.sampleRate
    }

    func interval(since earlier: Self) -> TimeInterval? {
        let frames = offset - earlier.offset
        if time.isHostTimeValid && earlier.time.isHostTimeValid {
            return AVAudioTime.seconds(forHostTime: time.hostTime)
                - AVAudioTime.seconds(forHostTime: earlier.time.hostTime) + frames
        }
        guard time.isSampleTimeValid, earlier.time.isSampleTimeValid,
              time.sampleRate == earlier.time.sampleRate, time.sampleRate > 0 else { return nil }
        return Double(time.sampleTime - earlier.time.sampleTime) / time.sampleRate + frames
    }
}

private final class PeakReader: Sendable {
    private struct Reading: Sendable {
        var peak = StereoPeak()
        var threshold: Float?
        var onset: MixerOnset?
    }

    private let pending = OSAllocatedUnfairLock(initialState: Reading())

    func arm(_ threshold: Float) {
        pending.withLock {
            $0.threshold = threshold
            $0.onset = nil
        }
    }

    var onset: MixerOnset? { pending.withLock { $0.onset } }

    func attach(_ node: AVAudioNode) {
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { [pending] buffer, time in
            let new = StereoPeak(buffer)
            // The tap owns this non-Sendable PCM buffer. Read it synchronously without retaining it.
            _ = pending.withLockIfAvailableUnchecked { reading in
                reading.peak.combine(new)
                // Only scan the first audible buffer of an explicitly armed strip.
                if let threshold = reading.threshold, new.left > threshold {
                    reading.onset = MixerOnset(buffer, time: time, threshold: threshold)
                    reading.threshold = nil
                }
            }
        }
    }

    func consume() -> StereoPeak {
        pending.withLock {
            let result = $0.peak
            $0.peak = StereoPeak()
            return result
        }
    }
}

/// Each channel sums all its regions after their gain and pan, before the output fader.
final class MixerLevels {
    private var buses = [UUID: EqualizerBus]()
    private var stereo: EqualizerBus?
    let offline: Bool

    init(offline: Bool = false) { self.offline = offline }
    private var readers = [UUID: PeakReader]()
    private var onsetThreshold: Float?

    /// Include strips added after arming so a live join shares the same observation window.
    func armOnsets(threshold: Float) {
        onsetThreshold = threshold
        for reader in readers.values { reader.arm(threshold) }
    }

    func onset(for track: UUID) -> MixerOnset? { readers[track]?.onset }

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
            if let onsetThreshold { reader.arm(onsetThreshold) }
            reader.attach(bus.ambience.reverb)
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
        let node: AVAudioNode = position == .pre ? bus.input : bus.unit
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in capture.append(buffer) }
        tappedNode = node
        analysis = (target, position, capture)
        return capture
    }

    func stopAnalysis() {
        tappedNode?.removeTap(onBus: 0)
        tappedNode = nil
        analysis = nil
    }

    func remove(_ id: UUID, from engine: AVAudioEngine) {
        guard let bus = buses.removeValue(forKey: id) else { return }
        if analysis?.target == .track(id) { stopAnalysis() }
        if readers.removeValue(forKey: id) != nil { bus.ambience.reverb.removeTap(onBus: 0) }
        tracks[id] = nil
        engine.detach(bus.input)
        engine.detach(bus.unit)
        engine.detach(bus.ambience.delay)
        bus.insert.detach()
    }

    func checkInserts() throws {
        if let issue = stereo?.insert.issue ?? buses.values.lazy.compactMap({ $0.insert.issue }).first {
            throw issue
        }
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
