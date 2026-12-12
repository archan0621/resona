import Accelerate
import Foundation
import os

struct AuditionReading {
    let correlation: Double?
    let spectrum: [Double]
}

/// The audio thread only copies selected samples into this fixed-size ring.
/// A missed display update must never stall the output.
final class AuditionRing: Sendable {
    private struct State {
        var left: [Float]
        var right: [Float]
        var next = 0
        var count = 0
        var fresh = false
        var bus = -1
        var gain: Float = 0
    }

    private let state: OSAllocatedUnfairLock<State>
    let size: Int

    init(rate: Double) {
        let size = rate > 96_000 ? 16384 : rate > 48_000 ? 8192 : 4096
        self.size = size
        state = OSAllocatedUnfairLock(initialState: State(left: .init(repeating: 0, count: size),
                                                         right: .init(repeating: 0, count: size)))
    }

    func clear() {
        state.withLock { $0.count = 0; $0.fresh = false }
    }

    func push(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, frames: Int, bus: Int, gain: Float) {
        guard frames > 0 else { return }
        _ = state.withLockIfAvailableUnchecked { buffer in
            if buffer.bus != bus || buffer.gain != gain {
                buffer.bus = bus
                buffer.gain = gain
                buffer.count = 0
            }
            var offset = max(0, frames - size)
            while offset < frames {
                let length = min(size - buffer.next, frames - offset)
                buffer.left.withUnsafeMutableBufferPointer {
                    $0.baseAddress!.advanced(by: buffer.next).update(from: left.advanced(by: offset), count: length)
                }
                buffer.right.withUnsafeMutableBufferPointer {
                    $0.baseAddress!.advanced(by: buffer.next).update(from: right.advanced(by: offset), count: length)
                }
                buffer.next = (buffer.next + length) % size
                buffer.count = min(buffer.count + length, size)
                offset += length
            }
            buffer.fresh = true
        }
    }

    func read(left: inout [Float], right: inout [Float]) -> Bool {
        state.withLockUnchecked { buffer in
            guard buffer.fresh else { return false }
            buffer.fresh = false
            let start = (buffer.next + size - buffer.count) % size
            let first = min(buffer.count, size - start)
            func copy(_ source: [Float], _ target: inout [Float]) {
                source.withUnsafeBufferPointer { from in
                    target.withUnsafeMutableBufferPointer { to in
                        let output = to.baseAddress!
                        let input = from.baseAddress!
                        output.update(from: input.advanced(by: start), count: first)
                        output.advanced(by: first).update(from: input, count: buffer.count - first)
                        output.advanced(by: buffer.count).update(repeating: 0, count: size - buffer.count)
                    }
                }
            }
            copy(buffer.left, &left)
            copy(buffer.right, &right)
            return true
        }
    }
}

final class AuditionMeters {
    private let ring: AuditionRing
    private let setup: vDSP_DFT_Setup?
    private let window: [Float]
    private let bands: [ClosedRange<Int>]
    private var left: [Float]
    private var right: [Float]
    private var real: [Float]
    private var imag: [Float]

    init(ring: AuditionRing, rate: Double) {
        self.ring = ring
        let size = ring.size
        setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        left = .init(repeating: 0, count: size)
        right = .init(repeating: 0, count: size)
        real = .init(repeating: 0, count: size)
        imag = .init(repeating: 0, count: size)
        let step = pow(min(20_000, rate * 0.49) / 20, 1.0 / 127)
        bands = (0..<128).map { i in
            let center = 20 * pow(step, Double(i)) * Double(size) / rate
            let lo = max(1, Int((center / sqrt(step)).rounded()))
            return lo...min(size / 2 - 1, max(lo, Int((center * sqrt(step)).rounded())))
        }
    }

    deinit {
        if let setup { vDSP_DFT_DestroySetup(setup) }
    }

    func read(stereo: Bool) -> AuditionReading? {
        guard let setup, ring.read(left: &left, right: &right) else { return nil }
        let power = Double(vDSP.sumOfSquares(left)) * Double(vDSP.sumOfSquares(right))
        let dot = Double(vDSP.dot(left, right))
        let correlation = stereo && power > 1e-18 && power.isFinite
            ? min(1, max(-1, dot / sqrt(power))) : nil

        // Pack the channels into one complex transform. Combining opposite bins
        // gives the mean channel power even for completely out-of-phase signals.
        vDSP.multiply(left, window, result: &left)
        vDSP.multiply(right, window, result: &right)
        vDSP_DFT_Execute(setup, left, right, &real, &imag)
        let size = ring.size
        let scale = 4 / Double(size * size)
        let spectrum = bands.map { band in
            var peak = 0.0
            for index in band {
                let mirror = size - index
                let positive = real[index] * real[index] + imag[index] * imag[index]
                let negative = real[mirror] * real[mirror] + imag[mirror] * imag[mirror]
                peak = max(peak, Double(positive + negative))
            }
            return min(0, 10 * log10(max(1e-9, peak * scale)))
        }
        return AuditionReading(correlation: correlation, spectrum: spectrum)
    }
}
