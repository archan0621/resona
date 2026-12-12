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

    func attach(_ node: AVAudioMixerNode) {
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { [pending] buffer, _ in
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
    private var buses = [UUID: AVAudioMixerNode]()
    private var readers = [UUID: PeakReader]()
    private let output = PeakReader()
    private(set) var tracks = [UUID: StereoPeak]()
    private(set) var master = StereoPeak()

    func destination(_ id: UUID, in engine: AVAudioEngine) -> AVAudioMixerNode {
        if let node = buses[id] { return node }
        let node = AVAudioMixerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: nil)
        buses[id] = node
        let reader = PeakReader()
        reader.attach(node)
        readers[id] = reader
        return node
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
