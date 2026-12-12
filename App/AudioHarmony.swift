import AVFoundation

struct AudioHarmony: Sendable {
    var chords = [ChordBlock]()
    var keys = [KeyEstimate]()

    static func analyze(_ stem: AudioStem, region: AudioRegion, bpm: Int) throws -> Self {
        try analyze(stem, region: region, tempoMap: MIDITempoMap(bpm: bpm, events: []))
    }

    static func analyze(_ stem: AudioStem, region: AudioRegion, tempoMap: MIDITempoMap) throws -> Self {
        let file = try stem.open()
        let divisor = max(1, Int((stem.rate / 44100).rounded()))
        let fft = SpectrumFFT(.high)
        let size = SpectrumResolution.high.rawValue
        let capacity = size * divisor
        let binWidth = stem.rate / Double(capacity)
        let grid = AudioFrameGrid(rate: stem.rate, tempoMap: tempoMap)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(capacity)) else {
            throw MIDIComposerError.renderingFailed
        }
        var result = Self()
        var evidence = [MIDINote]()
        let duration = region.duration(grid)
        let beat = MIDIComposition.ticksPerBeat
        var tick = 0
        file.framePosition = region.firstFrame
        var cursor = region.firstFrame
        while tick < duration {
            let step = tempoMap.bpm(at: region.startTick + tick) <= 180 ? beat / 2 : beat
            let end = min(duration, tick + step)
            defer { tick = end }
            let stop = min(region.endFrame, region.frame(at: region.startTick + end, grid: grid))
            guard stop > cursor else { continue }
            var frame = Chroma()
            // Spread the frames evenly over the beat rather than leaving a short tail.
            let pieces = max(1, Int((stop - cursor + Int64(capacity) - 1) / Int64(capacity)))
            for remaining in (1...pieces).reversed() {
                try Task.checkCancellation()
                let count = (stop - cursor) / Int64(remaining)
                guard count > 0 else { break }
                try file.read(into: buffer, frameCount: UInt32(count))
                guard buffer.frameLength == count else { throw AudioStem.Failure.missing(stem.name) }
                cursor += count
                guard Double(count) >= 0.045 * stem.rate else { continue }
                frame.include(fft.power(buffer, decimation: divisor), binWidth: binWidth)
            }
            let start = region.startTick + tick
            let length = end - tick
            let tones = frame.tones
            for tone in tones {
                evidence.append(MIDINote(pitch: tone, startTick: start, durationTicks: length))
            }
            guard let chord = frame.chord(tones) else { continue }
            if let last = result.chords.last, last.endTick == start, last.chord == chord {
                result.chords[result.chords.count - 1].durationTicks += length
            } else {
                result.chords.append(ChordBlock(chord: chord, startTick: start, durationTicks: length))
            }
        }
        result.keys = Array(KeyEstimate.rank(evidence).prefix(3))
        return result
    }
}

private struct Chroma {
    private var energy = [Double](repeating: 0, count: 12)
    private var strengths = [Int: Double]()

    mutating func include(_ power: [Float], binWidth: Double) {
        let first = max(2, Int(52 / binWidth))
        let end = min(power.count - 1, Int(1800 / binWidth))
        guard first < end, let peak = power[first..<end].max(), peak.isFinite, peak > 0.05 else { return }
        var fundamentals = [Double]()
        var weights = [Double](repeating: 0, count: 12)
        var peaks = [Int: Double]()
        for i in first..<end {
            let magnitude = power[i]
            guard magnitude > peak * 0.008, magnitude > power[i - 1], magnitude >= power[i + 1] else { continue }
            let a = log(max(1e-12, Double(power[i - 1])))
            let b = log(Double(magnitude))
            let c = log(max(1e-12, Double(power[i + 1])))
            let frequency = (Double(i) + 0.5 * (a - c) / (a - 2 * b + c)) * binWidth
            guard frequency.isFinite, frequency > 0 else { continue }
            let semitone = 69 + 12 * log2(frequency / 440)
            let pitch = Int(semitone.rounded())
            guard (28...96).contains(pitch), abs(semitone - Double(pitch)) < 0.43 else { continue }
            // Downweight upper partials of already detected fundamentals.
            let partial = fundamentals.contains { lower in
                let ratio = frequency / lower
                return (2...8).contains(ratio.rounded()) && abs(ratio / ratio.rounded() - 1) < 0.012
            }
            if !partial { fundamentals.append(frequency) }
            let weight = sqrt(Double(magnitude / peak)) * (partial ? 0.14 : 1)
            let index = pitch % 12
            weights[index] = max(weights[index], weight)
            if weight >= 0.18 { peaks[pitch] = max(peaks[pitch] ?? 0, weight) }
        }
        guard weights.filter({ $0 >= 0.28 }).count <= 7 else { return }
        for i in 0..<12 { energy[i] += weights[i] }
        for (pitch, weight) in peaks { strengths[pitch, default: 0] += weight }
    }

    var tones: [Int] {
        let peak = energy.max() ?? 0
        guard peak > 0 else { return [] }
        let classes = energy.indices.filter { energy[$0] >= peak * 0.22 }
            .sorted { energy[$0] > energy[$1] }
        return classes.prefix(5).compactMap { tone in
            strengths.keys.filter { $0 % 12 == tone && strengths[$0, default: 0] >= energy[tone] * 0.45 }.min()
        }
    }

    func chord(_ tones: [Int]) -> MIDIChord? {
        guard tones.count >= 3 else { return nil }
        let sum = energy.reduce(0, +)
        for count in stride(from: min(4, tones.count), through: 3, by: -1) {
            let pitches = tones.prefix(count)
            let weight = pitches.reduce(0.0) { $0 + energy[$1 % 12] }
            guard weight >= sum * 0.72 else { continue }
            if let match = MIDIChord.matches(pitches).first { return match }
        }
        return nil
    }
}
