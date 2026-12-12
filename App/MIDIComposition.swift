import AVFoundation
import Foundation

struct MIDINote: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var pitch: Int
    var startTick: Int
    var durationTicks: Int = 480
    var velocity: Int = 96
}

struct MIDIComposition: Codable, Equatable, Sendable {
    static let ticksPerBeat = 480
    static let ticksPerBar = ticksPerBeat * 4
    static let gridTicks = 120
    var bpm = 120
    var bars = 16
    var notes: [MIDINote] = []
    var regionBars: Int?

    var minimumRegionBars: Int {
        let lastTick = notes.map { $0.startTick + $0.durationTicks }.max() ?? 0
        return max(1, (lastTick + Self.ticksPerBar - 1) / Self.ticksPerBar)
    }

    var resolvedRegionBars: Int {
        min(bars, max(minimumRegionBars, regionBars ?? 1))
    }

    mutating func resizeRegion(to requestedBars: Int) {
        regionBars = min(bars, max(minimumRegionBars, requestedBars))
    }

    var duration: TimeInterval {
        Double(bars * 4 * Self.ticksPerBeat) * 60 / Double(bpm * Self.ticksPerBeat)
    }

    func excerpt(in ticks: Range<Int>, including ids: Set<UUID>? = nil) -> MIDIComposition? {
        let start = max(0, ticks.lowerBound)
        let end = min(bars * Self.ticksPerBar, ticks.upperBound)
        guard start < end else { return nil }

        let excerptNotes = notes.compactMap { note -> MIDINote? in
            if let ids, !ids.contains(note.id) { return nil }
            let noteStart = max(start, note.startTick)
            let noteEnd = min(end, note.startTick + note.durationTicks)
            guard noteStart < noteEnd else { return nil }
            var excerptNote = note
            excerptNote.startTick = noteStart - start
            excerptNote.durationTicks = noteEnd - noteStart
            return excerptNote
        }
        guard !excerptNotes.isEmpty else { return nil }
        let excerptBars = (end - start + Self.ticksPerBar - 1) / Self.ticksPerBar
        return MIDIComposition(bpm: bpm, bars: excerptBars, notes: excerptNotes)
    }

    func midiData(endTick: Int? = nil) -> Data {
        struct Event {
            let tick: Int
            let order: Int
            let bytes: [UInt8]
        }

        let tempo = 60_000_000 / bpm
        var events = [Event(tick: 0, order: 0, bytes: [0xFF, 0x51, 0x03,
            UInt8((tempo >> 16) & 0xFF), UInt8((tempo >> 8) & 0xFF), UInt8(tempo & 0xFF)]),
            Event(tick: 0, order: 0, bytes: [0xFF, 0x58, 0x04, 4, 2, 24, 8]),
            Event(tick: 0, order: 0, bytes: [0xC0, 0])]
        for note in notes {
            events.append(Event(tick: note.startTick, order: 2,
                                bytes: [0x90, UInt8(note.pitch), UInt8(note.velocity)]))
            events.append(Event(tick: note.startTick + note.durationTicks, order: 1,
                                bytes: [0x80, UInt8(note.pitch), 0]))
        }
        events.sort { ($0.tick, $0.order) < ($1.tick, $1.order) }

        var track = Data()
        var previousTick = 0
        for event in events {
            track.append(variableLength: event.tick - previousTick)
            track.append(contentsOf: event.bytes)
            previousTick = event.tick
        }
        track.append(variableLength: max(0, (endTick ?? bars * Self.ticksPerBar) - previousTick))
        track.append(contentsOf: [0xFF, 0x2F, 0])

        var data = Data([0x4D, 0x54, 0x68, 0x64]) // MThd
        data.append(bigEndian: 6, bytes: 4)
        data.append(bigEndian: 0, bytes: 2) // one-track Standard MIDI File
        data.append(bigEndian: 1, bytes: 2)
        data.append(bigEndian: Self.ticksPerBeat, bytes: 2)
        data.append(contentsOf: [0x4D, 0x54, 0x72, 0x6B]) // MTrk
        data.append(bigEndian: track.count, bytes: 4)
        data.append(track)
        return data
    }
}

private extension Data {
    mutating func append(bigEndian value: Int, bytes: Int) {
        for shift in (0..<bytes).reversed() {
            append(UInt8((value >> (shift * 8)) & 0xFF))
        }
    }

    mutating func append(variableLength value: Int) {
        var remaining = value
        var bytes = [UInt8(remaining & 0x7F)]
        remaining >>= 7
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0x7F) | 0x80, at: 0)
            remaining >>= 7
        }
        append(contentsOf: bytes)
    }
}

enum MIDIComposerError: LocalizedError {
    case soundBankMissing
    case renderingFailed

    var errorDescription: String? {
        switch self {
        case .soundBankMissing: "The macOS instrument sound bank is unavailable."
        case .renderingFailed: "The audio engine could not render the MIDI composition."
        }
    }
}

@MainActor
final class MIDITransport: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var position: TimeInterval = 0

    private var engine: AVAudioEngine?
    private var sequencer: AVAudioSequencer?
    private var duration: TimeInterval = 0

    func play(_ composition: MIDIComposition) throws {
        stop()
        let (engine, sequencer) = try Self.makeGraph(composition)
        try engine.start()
        sequencer.prepareToPlay()
        try sequencer.start()
        self.engine = engine
        self.sequencer = sequencer
        duration = composition.duration
        isPlaying = true
    }

    func update() {
        guard isPlaying, let sequencer else { return }
        position = min(duration, sequencer.currentPositionInSeconds)
        if position >= duration { stop() }
    }

    func stop() {
        sequencer?.stop()
        engine?.stop()
        sequencer = nil
        engine = nil
        position = 0
        isPlaying = false
    }

    nonisolated static func renderWAV(_ composition: MIDIComposition, to url: URL) throws {
        let (engine, sequencer) = try makeGraph(composition)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        sequencer.prepareToPlay()
        try sequencer.start()
        defer {
            sequencer.stop()
            engine.stop()
        }

        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false
        ])
        let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
        let totalFrames = AVAudioFramePosition((composition.duration + 1) * 44_100)
        var retryCount = 0
        while engine.manualRenderingSampleTime < totalFrames {
            let count = AVAudioFrameCount(min(4096, totalFrames - engine.manualRenderingSampleTime))
            switch try engine.renderOffline(count, to: buffer) {
            case .success:
                retryCount = 0
                try file.write(from: buffer)
            case .cannotDoInCurrentContext:
                retryCount += 1
                if retryCount > 20 { throw MIDIComposerError.renderingFailed }
            case .insufficientDataFromInputNode: throw MIDIComposerError.renderingFailed
            case .error: throw MIDIComposerError.renderingFailed
            @unknown default: throw MIDIComposerError.renderingFailed
            }
        }
    }

    nonisolated private static func makeGraph(_ composition: MIDIComposition) throws -> (AVAudioEngine, AVAudioSequencer) {
        let (engine, sampler) = try makePianoGraph()
        let sequencer = AVAudioSequencer(audioEngine: engine)
        try sequencer.load(from: composition.midiData(), options: [])
        for track in sequencer.tracks { track.destinationAudioUnit = sampler }
        return (engine, sequencer)
    }
}

@MainActor
final class MIDILivePiano {
    private var graph: (engine: AVAudioEngine, sampler: AVAudioUnitSampler)?

    func prepare() throws {
        if graph == nil { graph = try makePianoGraph() }
        if let graph, !graph.engine.isRunning { try graph.engine.start() }
    }

    func noteOn(_ pitch: UInt8, velocity: UInt8) throws {
        try prepare()
        graph?.sampler.startNote(pitch, withVelocity: velocity, onChannel: 0)
    }

    func noteOff(_ pitch: UInt8) {
        graph?.sampler.stopNote(pitch, onChannel: 0)
    }

    func setSustain(_ enabled: Bool) {
        graph?.sampler.sendController(64, withValue: enabled ? 127 : 0, onChannel: 0)
    }

    func silence() {
        setSustain(false)
        graph?.sampler.sendController(120, withValue: 0, onChannel: 0)
    }

    func close() {
        silence()
        graph?.engine.stop()
        graph = nil
    }
}

private nonisolated func makePianoGraph() throws -> (AVAudioEngine, AVAudioUnitSampler) {
    let soundBank = URL(fileURLWithPath:
        "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
    guard FileManager.default.fileExists(atPath: soundBank.path) else {
        throw MIDIComposerError.soundBankMissing
    }
    let engine = AVAudioEngine()
    let sampler = AVAudioUnitSampler()
    engine.attach(sampler)
    engine.connect(sampler, to: engine.mainMixerNode, format: nil)
    try sampler.loadSoundBankInstrument(at: soundBank, program: 0, bankMSB: 0x79, bankLSB: 0)
    return (engine, sampler)
}
