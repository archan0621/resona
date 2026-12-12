import Accelerate
import AVFoundation
import os

enum SpectrumPosition: String, CaseIterable {
    case pre = "Pre", post = "Post"
}

enum SpectrumResolution: Int, CaseIterable {
    case low = 2048, medium = 4096, high = 8192
}

/// The audio callback only writes to a fixed-size ring and never waits for the display.
final class SpectrumCapture: Sendable {
    private struct Ring {
        static let size = SpectrumResolution.high.rawValue
        var left = [Float](repeating: 0, count: size)
        var right = [Float](repeating: 0, count: size)
        var cursor = 0
        var rate = 0.0
        var fresh = false
    }

    private let ring = OSAllocatedUnfairLock(initialState: Ring())

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let frames = Int(buffer.frameLength)
        let stride = buffer.stride
        let left = channels[0]
        let right = channels[min(Int(buffer.format.channelCount) - 1, 1)]
        let rate = buffer.format.sampleRate
        _ = ring.withLockIfAvailableUnchecked { state in
            let size = Ring.size
            let count = min(size, frames)
            let first = min(size - state.cursor, count)
            func copy(_ input: UnsafeMutablePointer<Float>, into samples: inout [Float], cursor: Int) {
                let source = input.advanced(by: (frames - count) * stride)
                samples.withUnsafeMutableBufferPointer { out in
                    guard let target = out.baseAddress else { return }
                    if stride == 1 {
                        target.advanced(by: cursor).update(from: source, count: first)
                        if count > first { target.update(from: source.advanced(by: first), count: count - first) }
                    } else {
                        for i in 0..<count { target[(cursor + i) % size] = source[i * stride] }
                    }
                }
            }
            copy(left, into: &state.left, cursor: state.cursor)
            copy(right, into: &state.right, cursor: state.cursor)
            state.cursor = (state.cursor + count) % size
            state.rate = rate
            state.fresh = true
        }
    }

    func read(left: inout [Float], right: inout [Float]) -> Double? {
        ring.withLockUnchecked { state in
            guard state.fresh else { return nil }
            let count = left.count
            let start = (state.cursor + Ring.size - count) % Ring.size
            let first = min(count, Ring.size - start)
            func copy(_ input: [Float], into out: inout [Float]) {
                out[0..<first] = input[start..<(start + first)]
                if first < count { out[first..<count] = input[0..<(count - first)] }
            }
            copy(state.left, into: &left)
            copy(state.right, into: &right)
            state.fresh = false
            return state.rate
        }
    }
}

struct SpectrumFrame: Equatable {
    static let floor = -90.0
    static let columns = 480
    var values = [Double](repeating: floor, count: columns + 1)
    var peakHz = 0.0
    var peakDB = floor

    static func noteName(at frequency: Double) -> String {
        guard (20...20000).contains(frequency) else { return "—" }
        let pitch = 69 + 12 * log2(frequency / 440)
        return MIDINote.name(Int(pitch.rounded()))
    }

    mutating func merge(_ other: Self) {
        for i in values.indices { values[i] = max(values[i], other.values[i]) }
        if other.peakDB > peakDB {
            peakDB = other.peakDB
            peakHz = other.peakHz
        }
    }
}

/// Process the two channels independently to preserve panned and out-of-phase tones.
final class SpectrumFFT {
    private let setup: FFTSetup
    private let logSize: vDSP_Length
    private let size: Int
    private let window: [Float]
    private var left: [Float]
    private var right: [Float]
    private var real: [Float]
    private var imaginary: [Float]
    private var leftPower: [Float]
    private var rightPower: [Float]

    init(_ resolution: SpectrumResolution) {
        let count = resolution.rawValue
        size = count
        logSize = vDSP_Length(count.trailingZeroBitCount)
        setup = vDSP_create_fftsetup(logSize, FFTRadix(kFFTRadix2))!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: count, isHalfWindow: false)
        left = .init(repeating: 0, count: count)
        right = .init(repeating: 0, count: count)
        real = .init(repeating: 0, count: count / 2)
        imaginary = .init(repeating: 0, count: count / 2)
        leftPower = .init(repeating: 0, count: count / 2)
        rightPower = .init(repeating: 0, count: count / 2)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    private func transform(_ samples: inout [Float], power: inout [Float]) {
        let n = vDSP_Length(size / 2)
        vDSP_vmul(samples, 1, window, 1, &samples, 1, n * 2)
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                samples.withUnsafeBytes { bytes in
                    vDSP_ctoz(bytes.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, n)
                }
                vDSP_fft_zrip(setup, &split, 1, logSize, FFTDirection(FFT_FORWARD))
                split.imagp[0] = 0
                vDSP_zvmags(&split, 1, &power, 1, n)
            }
        }
    }

    /// Combine channel powers after the transform so opposite phases cannot cancel.
    func power(_ buffer: AVAudioPCMBuffer, decimation: Int) -> [Float] {
        guard let channels = buffer.floatChannelData else { return [] }
        let frames = Int(buffer.frameLength)
        let count = min(size, frames / decimation)
        let offset = (size - count) / 2
        for i in 0..<size {
            left[i] = 0
            right[i] = 0
        }
        let rightIndex = min(1, Int(buffer.format.channelCount) - 1)
        for i in 0..<count {
            var l: Float = 0, r: Float = 0
            for j in 0..<decimation {
                let index = (i * decimation + j) * buffer.stride
                l += channels[0][index]
                r += channels[rightIndex][index]
            }
            left[offset + i] = l / Float(decimation)
            right[offset + i] = r / Float(decimation)
        }
        transform(&left, power: &leftPower)
        transform(&right, power: &rightPower)
        return vDSP.maximum(leftPower, rightPower)
    }

    func measure(_ capture: SpectrumCapture) -> SpectrumFrame? {
        guard let rate = capture.read(left: &left, right: &right), rate > 0 else { return nil }
        transform(&left, power: &leftPower)
        transform(&right, power: &rightPower)
        let hz = rate / Double(size)
        let limit = min(leftPower.count - 1, Int(20000 / hz))
        let start = max(1, Int(ceil(20 / hz)))
        var frame = SpectrumFrame()
        guard start <= limit else { return frame }
        let scale = 4 / Double(size * size)
        func db(_ index: Int) -> Double {
            10 * log10(max(1e-12, Double(max(leftPower[index], rightPower[index])) * scale))
        }
        var strongest = start
        var previous = 0
        var previousDB = SpectrumFrame.floor
        for index in start...limit {
            let level = max(SpectrumFrame.floor, db(index))
            let x = min(SpectrumFrame.columns, Int((log10(Double(index) * hz / 20) / 3 * Double(SpectrumFrame.columns)).rounded()))
            if x > previous + 1 {
                for j in (previous + 1)..<x {
                    frame.values[j] = previousDB + (level - previousDB) * Double(j - previous) / Double(x - previous)
                }
            }
            frame.values[x] = max(frame.values[x], level)
            previous = x
            previousDB = level
            if level > frame.peakDB {
                frame.peakDB = level
                strongest = index
            }
        }
        if frame.peakDB > SpectrumFrame.floor {
            frame.peakHz = Double(strongest) * hz
            if strongest > 1 && strongest + 1 < leftPower.count {
                let a = db(strongest - 1), b = db(strongest), c = db(strongest + 1)
                if a < b && c < b {
                    let delta = 0.5 * (a - c) / (a - 2 * b + c)
                    frame.peakHz += delta * hz
                    frame.peakDB = b - 0.25 * (a - c) * delta
                }
            }
        }
        return frame
    }
}
