import Accelerate
import AVFoundation
import Combine
import Darwin
import os

enum AuditionTrack: Hashable {
    case original
    case preset(FactoryPreset)
}

@MainActor
final class AuditionTransport: ObservableObject {
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var duration: TimeInterval = 0

    private var mix: AuditionMix?
    private var sourceAccess: AudioFileAccess?
    private var selected: AuditionTrack = .original
    private var playbackStart: AVAudioFramePosition?

    func prepare(source: URL, previews: [FactoryPreset: FactoryPreview]) async throws {
        let access = AudioFileAccess(url: source)
        var files: [AuditionTrack: URL] = [.original: source]
        for preset in FactoryPreset.allCases {
            guard let preview = previews[preset] else { throw AuditionError.missingTrack }
            files[.preset(preset)] = preview.url
        }
        let prepared = try await AuditionMix(files: files)

        reset()
        sourceAccess = access
        mix = prepared
        duration = Double(prepared.frameCount) / prepared.sampleRate
    }

    func select(_ track: AuditionTrack, level: Float) {
        guard mix?.select(track, level: level) == true else { return }
        selected = track
    }

    func toggle() throws {
        if isPlaying {
            pause()
        } else {
            try play()
        }
    }

    private func play() throws {
        guard !isPlaying, let mix else { return }
        let offset = position >= duration ? 0 : position
        let frame = min(mix.frameCount - 1, AVAudioFramePosition((offset * mix.sampleRate).rounded()))
        mix.schedule(from: frame)
        do {
            if !mix.engine.isRunning { try mix.engine.start() }
        } catch {
            mix.stop()
            throw error
        }
        mix.play(at: mix.synchronizedStartTime())
        playbackStart = frame
        position = Double(frame) / mix.sampleRate
        isPlaying = true
    }

    func pause() {
        guard isPlaying else { return }
        position = currentPosition()
        stopPlayback()
    }

    func seek(_ time: TimeInterval) throws {
        guard mix != nil else { return }
        let resume = isPlaying
        pause()
        position = min(duration, max(0, time))
        if resume && position < duration { try play() }
    }

    func update() {
        guard isPlaying else { return }
        if mix?.engine.isRunning != true {
            stopPlayback()
            return
        }

        let now = currentPosition()
        if position != now { position = now }
        if now >= duration { stopPlayback() }
    }

    func setLevel(_ level: Float) {
        _ = mix?.select(selected, level: level)
    }

    func reset() {
        stopPlayback()
        mix = nil
        sourceAccess = nil
        selected = .original
        position = 0
        duration = 0
    }

    private func currentPosition() -> TimeInterval {
        guard let playbackStart, let mix, let renderedFrames = mix.renderedFrames else { return position }
        let frame = playbackStart + renderedFrames
        return min(duration, Double(frame) / mix.sampleRate)
    }

    private func stopPlayback() {
        mix?.stop()
        playbackStart = nil
        isPlaying = false
    }
}

@MainActor
final class AuditionMix {
    let engine = AVAudioEngine()
    let frameCount: AVAudioFramePosition
    let sampleRate: Double

    private struct Input {
        let file: AVAudioFile
        let player: AVAudioPlayerNode
        let bus: Int
    }

    private var inputs: [AuditionTrack: Input] = [:]
    private let selectorNode: AVAudioUnit
    private let selector: AuditionSelectorUnit

    init(files: [AuditionTrack: URL]) async throws {
        guard let source = files[.original] else { throw AuditionError.missingTrack }
        let original = try AVAudioFile(forReading: source)
        frameCount = original.length
        sampleRate = original.processingFormat.sampleRate
        guard frameCount > 0 && frameCount <= AVAudioFrameCount.max else { throw AuditionError.format }

        let format = original.processingFormat
        // This selector is registered in the app process as an AUv3 subclass.
        let unit = try await AVAudioUnit.instantiate(with: AuditionSelectorUnit.component, options: .loadInProcess)
        guard let selector = unit.auAudioUnit as? AuditionSelectorUnit else { throw AuditionError.selectorUnavailable }
        self.selector = selector
        selectorNode = unit
        try selector.configure(format: format, trackCount: files.count)
        engine.attach(unit)
        engine.connect(unit, to: engine.mainMixerNode, format: format)

        let tracks = [(.original, source)] + files.filter { $0.key != .original }.map { ($0.key, $0.value) }
        for (bus, entry) in tracks.enumerated() {
            let (track, url) = entry
            let file = track == .original ? original : try AVAudioFile(forReading: url)
            let fileFormat = file.processingFormat
            guard file.length == frameCount, fileFormat.sampleRate == sampleRate,
                  fileFormat.channelCount == format.channelCount else {
                throw AuditionError.format
            }

            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: unit, fromBus: 0, toBus: AVAudioNodeBus(bus), format: format)
            inputs[track] = Input(file: file, player: player, bus: bus)
        }
    }

    @discardableResult
    func select(_ track: AuditionTrack, level: Float) -> Bool {
        guard let active = inputs[track] else { return false }
        selector.select(bus: active.bus, level: level)
        return true
    }

    func schedule(from frame: AVAudioFramePosition) {
        let remaining = AVAudioFrameCount(frameCount - frame)
        let start = AVAudioTime(sampleTime: 0, atRate: sampleRate)
        for input in inputs.values {
            input.player.scheduleSegment(input.file, startingFrame: frame, frameCount: remaining,
                                         at: start, completionHandler: nil)
        }
    }

    func synchronizedStartTime() -> AVAudioTime {
        let now = mach_absolute_time()
        let lead = AVAudioTime.hostTime(forSeconds: 0.075)
        let hostStart = AVAudioTime(hostTime: now + lead)
        // The selector pulls all channels at this same node sample time.
        guard let clock = selectorNode.lastRenderTime, clock.isSampleTimeValid, clock.isHostTimeValid,
              clock.sampleRate == sampleRate,
              clock.hostTime >= now - min(now, lead), clock.hostTime < hostStart.hostTime,
              let sampleStart = hostStart.extrapolateTime(fromAnchor: clock),
              sampleStart.isSampleTimeValid else { return hostStart }
        return AVAudioTime(sampleTime: sampleStart.sampleTime, atRate: sampleRate)
    }

    var renderedFrames: AVAudioFramePosition? {
        guard let player = inputs[.original]?.player, let clock = player.lastRenderTime,
              let time = player.playerTime(forNodeTime: clock), time.isSampleTimeValid else { return nil }
        return max(0, time.sampleTime)
    }

    func play(at time: AVAudioTime?) {
        for input in inputs.values { input.player.play(at: time) }
    }

    func stop() {
        if engine.isRunning { engine.pause() }
        for input in inputs.values { input.player.stop() }
    }
}

private final class AuditionSelectorUnit: AUAudioUnit, @unchecked Sendable {
    static let component: AudioComponentDescription = {
        let description = AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: 0x52534664, // RSFd
            componentManufacturer: 0x52736E61,
            componentFlags: AudioComponentFlags.sandboxSafe.rawValue, componentFlagsMask: 0)
        registerSubclass(AuditionSelectorUnit.self, as: description, name: "Resona: Audition Selector", version: 1)
        return description
    }()

    private struct Selection {
        var bus = 0
        var level: Float = 1
    }

    private let selection = OSAllocatedUnfairLock(initialState: Selection())
    private var inputBusArray: AUAudioUnitBusArray!
    private var outputBusArray: AUAudioUnitBusArray!
    private var render: AUInternalRenderBlock?

    override var inputBusses: AUAudioUnitBusArray { inputBusArray }
    override var outputBusses: AUAudioUnitBusArray { outputBusArray }

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else {
            throw AuditionError.format
        }
        inputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .input,
                                           busses: [try AUAudioUnitBus(format: format)])
        outputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .output,
                                            busses: [try AUAudioUnitBus(format: format)])
    }

    func configure(format: AVAudioFormat, trackCount: Int) throws {
        guard format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else { throw AuditionError.format }
        let buses = try (0..<trackCount).map { _ in try AUAudioUnitBus(format: format) }
        inputBusArray.replaceBusses(buses)
        try outputBusArray[0].setFormat(format)
    }

    func select(bus: Int, level: Float) {
        selection.withLock { $0 = Selection(bus: bus, level: level) }
    }

    override func allocateRenderResources() throws {
        let format = outputBusArray[0].format
        let trackCount = inputBusArray.count
        let capacity = maximumFramesToRender
        guard format.commonFormat == .pcmFormatFloat32, !format.isInterleaved,
              (0..<trackCount).allSatisfy({ bus in
                  let input = inputBusArray[bus].format
                  return input.commonFormat == .pcmFormatFloat32 && !input.isInterleaved
                      && input.channelCount == format.channelCount && input.sampleRate == format.sampleRate
              }),
              let scratch = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw AuditionError.format
        }
        try super.allocateRenderResources()
        let selection = selection
        let silence = AudioUnitRenderActionFlags.unitRenderAction_OutputIsSilence.rawValue
        let inputData = scratch.mutableAudioBufferList
        let scratchChannels = scratch.floatChannelData!
        let spare = UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList)
        var active = Selection()

        render = { [scratch, output] flags, timestamp, frameCount, _, outputData, _, pullInput in
            defer {
                withExtendedLifetime(scratch) {}
                withExtendedLifetime(output) {}
            }
            guard let pullInput else { return kAudioUnitErr_NoConnection }
            guard frameCount <= capacity else { return kAudioUnitErr_TooManyFramesToProcess }
            // A coincident UI write can wait until the next audio block.
            if let selected = selection.withLockIfAvailableUnchecked({ $0 }) {
                active = selected
            }

            // Advance every player over the same frames. Only one reaches the output.
            let count = Int(frameCount)
            let byteCount = UInt32(count * MemoryLayout<Float>.stride)
            let out = UnsafeMutableAudioBufferListPointer(outputData)
            guard out.count == spare.count else { return kAudioUnitErr_FormatNotSupported }
            for channel in out.indices {
                if out[channel].mData == nil { out[channel].mData = spare[channel].mData }
                out[channel].mDataByteSize = byteCount
            }
            let input = UnsafeMutableAudioBufferListPointer(inputData)
            for bus in 0..<trackCount {
                for channel in input.indices {
                    input[channel].mData = UnsafeMutableRawPointer(scratchChannels[channel])
                    input[channel].mDataByteSize = byteCount
                }
                var inputFlags = flags.pointee & ~silence
                let status = pullInput(&inputFlags, timestamp, frameCount, bus, inputData)
                if status != noErr { return status }
                guard bus == active.bus else { continue }
                let isSilent = inputFlags & silence != 0 || active.level == 0
                for channel in out.indices {
                    let destination = out[channel].mData!.assumingMemoryBound(to: Float.self)
                    if isSilent {
                        memset(destination, 0, Int(byteCount))
                    } else {
                        guard let samples = input[channel].mData?.assumingMemoryBound(to: Float.self) else {
                            return kAudioUnitErr_InvalidPropertyValue
                        }
                        var gain = active.level
                        vDSP_vsmul(samples, 1, &gain, destination, 1, vDSP_Length(count))
                    }
                }
                if isSilent { flags.pointee |= silence } else { flags.pointee &= ~silence }
            }
            return noErr
        }
    }

    override func deallocateRenderResources() {
        render = nil
        super.deallocateRenderResources()
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        { [unowned self] flags, timestamp, frameCount, bus, output, events, pullInput in
            guard let render else { return kAudioUnitErr_Uninitialized }
            return render(flags, timestamp, frameCount, bus, output, events, pullInput)
        }
    }
}

private enum AuditionError: LocalizedError {
    case missingTrack, format, selectorUnavailable

    var errorDescription: String? {
        switch self {
        case .missingTrack: "Couldn’t prepare all preset WAVs for playback."
        case .format: "The preset WAVs don’t share the source’s frame count, sample rate, and channels."
        case .selectorUnavailable: "Couldn’t initialize the preset playback selector."
        }
    }
}

private final class AudioFileAccess {
    private let url: URL
    private let scoped: Bool

    init(url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}
