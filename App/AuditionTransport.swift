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
    @Published private(set) var loopRange: Range<TimeInterval>?

    private var mix: AuditionMix?
    private var sourceAccess: AudioFileAccess?
    private var selected: AuditionTrack = .original
    private var playbackStart: AVAudioFramePosition?
    private var loopFrames: Range<AVAudioFramePosition>?

    init(mix: AuditionMix? = nil) {
        self.mix = mix
        if let mix { duration = Double(mix.frameCount) / mix.sampleRate }
    }

    @discardableResult
    func prepare(source: URL, previews: [FactoryPreset: FactoryPreview]) async throws
        -> (position: TimeInterval, loop: Range<TimeInterval>?, playing: Bool) {
        let access = AudioFileAccess(url: source)
        var files: [AuditionTrack: URL] = [.original: source]
        for preset in FactoryPreset.allCases {
            guard let preview = previews[preset] else { throw AuditionError.missingTrack }
            files[.preset(preset)] = preview.url
        }
        let prepared = try await AuditionMix(files: files)

        // The old mix stays interactive while the replacement graph is built.
        // Read its sample clock now, including any pause or seek during the await.
        let previous = (position: currentPosition(), loop: loopRange, playing: isPlaying)
        reset()
        sourceAccess = access
        mix = prepared
        duration = Double(prepared.frameCount) / prepared.sampleRate
        return previous
    }

    func select(_ track: AuditionTrack, level: Float) {
        guard mix?.select(track, level: level) == true else { return }
        selected = track
    }

    func setMono(_ enabled: Bool) { mix?.setMono(enabled) }

    func readMeters() -> AuditionReading? { mix?.readMeters() }

    func toggle() throws {
        if isPlaying {
            pause()
        } else {
            try play()
        }
    }

    private func play() throws {
        guard !isPlaying, let mix else { return }
        let frame = playbackFrame(at: position, in: mix)
        do {
            if let loopFrames { try mix.scheduleLoop(loopFrames, from: frame) }
            else { mix.schedule(from: frame) }
            if !mix.engine.isRunning { try mix.engine.start() }
        } catch {
            mix.stop()
            throw error
        }
        mix.play(at: mix.engine.isInManualRenderingMode ? nil : mix.synchronizedStartTime())
        playbackStart = frame
        position = Double(frame) / mix.sampleRate
        isPlaying = true
    }

    func pause() {
        guard isPlaying else { return }
        position = currentPosition()
        stopPlayback()
    }

    func seek(_ time: TimeInterval, clearingLoop: Bool = false) throws {
        guard let mix, time.isFinite else { return }
        let resume = isPlaying
        pause()
        if clearingLoop, loopFrames != nil {
            loopFrames = nil
            loopRange = nil
        }
        let frame = frameIndex(time, in: mix)
        position = Double(loopFrames == nil ? frame : playbackFrame(at: time, in: mix)) / mix.sampleRate
        if resume && position < duration { try play() }
    }

    func setLoop(_ range: Range<TimeInterval>?) throws {
        guard let mix else { return }
        var frames: Range<AVAudioFramePosition>?
        if let range {
            guard range.lowerBound.isFinite, range.upperBound.isFinite else { throw AuditionError.loopRange }
            let lower = frameIndex(range.lowerBound, in: mix)
            let upper = frameIndex(range.upperBound, in: mix)
            let minimum = min(mix.frameCount, AVAudioFramePosition((mix.sampleRate / 4).rounded()))
            guard upper > lower, upper - lower >= minimum else { throw AuditionError.loopRange }
            frames = lower..<upper
        }
        guard frames != loopFrames else { return }
        let resume = isPlaying
        pause()
        loopFrames = frames
        loopRange = frames.map { Double($0.lowerBound) / mix.sampleRate ..< Double($0.upperBound) / mix.sampleRate }
        if frames != nil { position = Double(playbackFrame(at: position, in: mix)) / mix.sampleRate }
        if resume { try play() }
    }

    private func frameIndex(_ time: TimeInterval, in mix: AuditionMix) -> AVAudioFramePosition {
        min(mix.frameCount, AVAudioFramePosition((min(duration, max(0, time)) * mix.sampleRate).rounded()))
    }

    private func playbackFrame(at time: TimeInterval, in mix: AuditionMix) -> AVAudioFramePosition {
        let frame = frameIndex(time, in: mix)
        if let loopFrames { return loopFrames.contains(frame) ? frame : loopFrames.lowerBound }
        return frame == mix.frameCount ? 0 : frame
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
        loopFrames = nil
        loopRange = nil
        position = 0
        duration = 0
    }

    private func currentPosition() -> TimeInterval {
        guard let playbackStart, let mix, let renderedFrames = mix.renderedFrames else { return position }
        if let loopFrames {
            let offset = playbackStart - loopFrames.lowerBound + renderedFrames
            let frame = loopFrames.lowerBound + offset % (loopFrames.upperBound - loopFrames.lowerBound)
            return Double(frame) / mix.sampleRate
        }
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
    private var cachedRange: Range<AVAudioFramePosition>?
    private var loopBuffers: [AuditionTrack: (first: AVAudioFramePosition, pcm: AVAudioPCMBuffer)] = [:]
    private var stream: AuditionLoopStream?
    private var manualStart: AVAudioFramePosition?
    private let selectorNode: AVAudioUnit
    private let selector: AuditionSelectorUnit
    private let meters: AuditionMeters
    private let stereo: Bool

    func setMono(_ enabled: Bool) { selector.setMono(enabled && stereo) }
    func readMeters() -> AuditionReading? { meters.read(stereo: stereo) }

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
        let ring = AuditionRing(rate: sampleRate)
        meters = AuditionMeters(ring: ring, rate: sampleRate)
        stereo = format.channelCount == 2
        try selector.configure(format: format, trackCount: files.count, ring: ring)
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

    func scheduleLoop(_ range: Range<AVAudioFramePosition>, from frame: AVAudioFramePosition) throws {
        guard range.lowerBound >= 0, range.upperBound <= frameCount, range.contains(frame),
              let format = inputs[.original]?.file.processingFormat else { throw AuditionError.loopRange }
        // Bound decoded PCM across the whole preset bank. The short-loop path
        // also handles several wraps in one render block without a callback.
        let bytesPerFrame = Int(format.channelCount) * MemoryLayout<Float>.size
        let capacity = min(65_536, (8 * 1024 * 1024) / (bytesPerFrame * inputs.count))
        if cachedRange != range {
            loopBuffers.removeAll()
            cachedRange = range
        }
        if range.count <= capacity {
            let start = AVAudioTime(sampleTime: 0, atRate: sampleRate)
            for (track, input) in inputs {
                let buffer = try loopBuffer(track, file: input.file, range: range, from: frame)
                input.player.scheduleBuffer(buffer, at: start, options: .loops, completionHandler: nil)
            }
        } else {
            let bank = AuditionLoopStream(inputs: inputs.values.map { ($0.file, $0.player) },
                                          range: range, rate: sampleRate)
            stream = bank
            bank.schedule(from: frame)
        }
    }

    // Cache one period per player. Rotate into a fresh buffer when seeking so
    // a buffer previously handed to the engine is never mutated in place.
    private func loopBuffer(_ track: AuditionTrack, file: AVAudioFile, range: Range<AVAudioFramePosition>,
                            from frame: AVAudioFramePosition) throws -> AVAudioPCMBuffer {
        let count = AVAudioFrameCount(range.count)
        if loopBuffers[track] == nil {
            guard let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else {
                throw AuditionError.format
            }
            file.framePosition = range.lowerBound
            try file.read(into: pcm, frameCount: count)
            guard pcm.frameLength == count else { throw AuditionError.format }
            loopBuffers[track] = (range.lowerBound, pcm)
        }
        guard let cached = loopBuffers[track] else { throw AuditionError.missingTrack }
        if cached.first == frame { return cached.pcm }
        let offset = (Int(frame - cached.first) + range.count) % range.count
        let tail = range.count - offset
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count),
              let channels = buffer.floatChannelData,
              let samples = cached.pcm.floatChannelData else { throw AuditionError.format }
        buffer.frameLength = count
        for ch in 0..<Int(file.processingFormat.channelCount) {
            channels[ch].update(from: samples[ch].advanced(by: offset), count: tail)
            channels[ch].advanced(by: tail).update(from: samples[ch], count: offset)
        }
        loopBuffers[track] = (frame, buffer)
        return buffer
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
        if let manualStart {
            let elapsed = max(0, engine.manualRenderingSampleTime - manualStart)
            return AVAudioFramePosition((Double(elapsed) * sampleRate / engine.manualRenderingFormat.sampleRate).rounded())
        }
        guard let player = inputs[.original]?.player, let clock = player.lastRenderTime,
              let time = player.playerTime(forNodeTime: clock), time.isSampleTimeValid else { return nil }
        return max(0, time.sampleTime)
    }

    func play(at time: AVAudioTime?) {
        manualStart = engine.isInManualRenderingMode ? engine.manualRenderingSampleTime : nil
        for input in inputs.values { input.player.play(at: time) }
    }

    func stop() {
        if engine.isRunning { engine.pause() }
        selector.ring?.clear()
        manualStart = nil
        stream?.cancel()
        stream = nil
        for input in inputs.values { input.player.stop() }
    }
}

/// The selector advances the entire bank together. Whichever player first
/// reports consuming a period replenishes every player, so a delayed callback
/// on one bus cannot leave that bus a period behind the others.
private final class AuditionLoopStream: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Resona.AuditionLoop", qos: .userInitiated)
    private let inputs: [(file: AVAudioFile, player: AVAudioPlayerNode)]
    private let range: Range<AVAudioFramePosition>
    private let lead: Int
    private var scheduled = 0
    private var cancelled = false

    init(inputs: [(AVAudioFile, AVAudioPlayerNode)], range: Range<AVAudioFramePosition>, rate: Double) {
        self.inputs = inputs
        self.range = range
        // Queue segment descriptors, not decoded periods. Allow extra headroom
        // for short periods and high sample rates, bounding the work per bank.
        lead = max(3, min(8, Int(ceil(12 * rate / Double(range.count)))))
    }

    func schedule(from frame: AVAudioFramePosition) {
        queue.sync {
            if frame != range.lowerBound {
                for (file, player) in inputs {
                    player.scheduleSegment(file, startingFrame: frame, frameCount: AVAudioFrameCount(range.upperBound - frame),
                                           at: nil, completionHandler: nil)
                }
            }
            refill(consumed: 0)
        }
    }

    private func refill(consumed: Int) {
        guard !cancelled else { return }
        // Late or duplicate completions cannot append extra periods.
        while scheduled < consumed + lead {
            scheduled += 1
            let period = scheduled
            for (file, player) in inputs {
                player.scheduleSegment(file, startingFrame: range.lowerBound, frameCount: AVAudioFrameCount(range.count),
                                       at: nil, completionCallbackType: .dataConsumed) { [weak self] _ in
                    self?.queue.async { [weak self] in self?.refill(consumed: period) }
                }
            }
        }
    }

    func cancel() {
        // Drain any batch already in flight before stop() reuses the players.
        queue.sync { cancelled = true }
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
        var mono = false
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

    private(set) var ring: AuditionRing?

    func configure(format: AVAudioFormat, trackCount: Int, ring: AuditionRing) throws {
        self.ring = ring
        guard format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else { throw AuditionError.format }
        let buses = try (0..<trackCount).map { _ in try AUAudioUnitBus(format: format) }
        inputBusArray.replaceBusses(buses)
        try outputBusArray[0].setFormat(format)
    }

    func select(bus: Int, level: Float) {
        selection.withLock { $0.bus = bus; $0.level = level }
    }

    func setMono(_ enabled: Bool) {
        selection.withLock { $0.mono = enabled }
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
        let ring = ring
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
                let left = out[0].mData!.assumingMemoryBound(to: Float.self)
                let right = out[out.count - 1].mData!.assumingMemoryBound(to: Float.self)
                ring?.push(left, right, frames: count, bus: bus, gain: active.level)
                if active.mono && out.count == 2 && !isSilent {
                    var half: Float = 0.5
                    vDSP_vadd(left, 1, right, 1, left, 1, vDSP_Length(count))
                    vDSP_vsmul(left, 1, &half, left, 1, vDSP_Length(count))
                    right.update(from: left, count: count)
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
    case missingTrack, format, selectorUnavailable, loopRange

    var errorDescription: String? {
        switch self {
        case .missingTrack: "Couldn’t prepare all preset WAVs for playback."
        case .format: "The preset WAVs don’t share the source’s frame count, sample rate, and channels."
        case .selectorUnavailable: "Couldn’t initialize the preset playback selector."
        case .loopRange: "Select at least 0.25 seconds or the entire file if it is shorter."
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
