import Accelerate
import AVFoundation
import SwiftUI

struct MasterWaveformData: Sendable {
    let duration: Double
    let focus: Range<Double>
    let peaks: [Float]
    let peak: Float
    fileprivate let rms: [Float]
    fileprivate let id = UUID()

    static func load(url: URL) async throws -> Self {
        let reader = Task.detached(priority: .userInitiated) { try analyze(url) }
        return try await withTaskCancellationHandler {
            try await reader.value
        } onCancel: {
            reader.cancel()
        }
    }

    private static func analyze(_ url: URL) throws -> Self {
        try Task.checkCancellation()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let rate = format.sampleRate
        let frames = Int(file.length)
        let channels = Int(format.channelCount)
        guard frames > 0, channels > 0, rate.isFinite, rate > 0,
              let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768),
              let samples = block.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }

        // Peak columns preserve individual attacks. Separate quarter-second windows
        // give sustained musical energy more weight than an isolated peak.
        let columnFrames = (frames - 1) / 8192 + 1
        let windowFrames = max((frames - 1) / 32768 + 1, Int((rate / 4).rounded()))
        var peaks = [Float]()
        var rms = [Float]()
        var energy = [Double]()
        var offset = 0
        var columnPeak: Float = 0
        var columnPower = 0.0
        var windowPower = 0.0
        while offset < frames {
            try Task.checkCancellation()
            let requested = AVAudioFrameCount(min(Int(block.frameCapacity), frames - offset))
            try file.read(into: block, frameCount: requested)
            guard block.frameLength > 0 else { break }
            var local = 0
            while local < Int(block.frameLength) {
                let count = min(Int(block.frameLength) - local, columnFrames - offset % columnFrames,
                                windowFrames - offset % windowFrames)
                var power = 0.0
                for channel in 0..<channels {
                    let start = samples[channel].advanced(by: local)
                    var maximum: Float = 0
                    var squares: Float = 0
                    vDSP_maxmgv(start, 1, &maximum, vDSP_Length(count))
                    vDSP_svesq(start, 1, &squares, vDSP_Length(count))
                    guard squares.isFinite, maximum.isFinite else { throw CocoaError(.fileReadCorruptFile) }
                    columnPeak = max(columnPeak, maximum)
                    power += Double(squares)
                }
                power /= Double(channels)
                columnPower += power
                windowPower += power
                offset += count
                local += count
                if offset.isMultiple(of: columnFrames) {
                    peaks.append(columnPeak)
                    rms.append(Float(sqrt(columnPower / Double(columnFrames))))
                    columnPower = 0
                    columnPeak = 0
                }
                if offset.isMultiple(of: windowFrames) {
                    energy.append(windowPower / Double(windowFrames))
                    windowPower = 0
                }
            }
        }
        guard offset > 0 else { throw CocoaError(.fileReadCorruptFile) }
        if offset % columnFrames != 0 {
            peaks.append(columnPeak)
            rms.append(Float(sqrt(columnPower / Double(offset % columnFrames))))
        }
        if offset % windowFrames != 0 { energy.append(windowPower / Double(windowFrames)) }
        let duration = Double(offset) / rate
        let focus = representative(energy, interval: Double(windowFrames) / rate, duration: duration)
        return Self(duration: duration, focus: focus, peaks: peaks, peak: peaks.max() ?? 0, rms: rms)
    }

    private static func representative(_ power: [Double], interval: Double, duration: Double) -> Range<Double> {
        let length = min(12, duration)
        guard duration > length, power.contains(where: { $0 > 0 }) else { return 0..<length }
        let count = min(power.count, max(1, Int((length / interval).rounded())))
        // Compress RMS before scoring. Brief loud transients cannot outweigh a full phrase.
        let scores = power.map { sqrt(sqrt($0)) }
        let middle = Double(scores.count - count) / 2
        var sum = 0.0
        var best = 0
        var high = -Double.infinity
        for i in scores.indices {
            sum += scores[i]
            if i >= count { sum -= scores[i - count] }
            let start = i + 1 - count
            guard start >= 0 else { continue }
            if sum > high + 1e-8 || (abs(sum - high) < 1e-8 && abs(Double(start) - middle) < abs(Double(best) - middle)) {
                high = sum
                best = start
            }
        }
        let start = min(duration - length, Double(best) * interval)
        return start..<min(duration, start + length)
    }
}

struct MasterWaveform: View {
    let data: MasterWaveformData
    let position: Double
    let loop: Range<Double>?
    let seek: (Double) -> Void
    let selectLoop: (Range<Double>?) -> Void

    @GestureState private var selection: Range<Double>?
    @State private var pointer: Double?
    @State private var cache = EnvelopeCache()

    private let mint = Color(red: 0.32, green: 0.92, blue: 0.78)
    private let amber = Color(red: 1.0, green: 0.73, blue: 0.30)
    private let ruler = 21.0

    // Resize the peak envelope only when the source or canvas changes, not on every clock tick.
    private final class EnvelopeCache {
        var source: UUID?
        var size = CGSize.zero
        var peaks = Path()
        var body = Path()

        func prepare(_ data: MasterWaveformData, size: CGSize, ruler: Double) {
            guard source != data.id || self.size != size else { return }
            source = data.id
            self.size = size
            peaks = Path()
            body = Path()
            let count = max(1, Int(size.width / 2))
            let middle = (size.height + ruler) / 2
            let radius = max(0, (size.height - ruler) / 2 - 6)
            let reference = max(0.01, Double(data.peak))
            for i in 0..<count {
                let first = i * data.peaks.count / count
                let end = max(first + 1, (i + 1) * data.peaks.count / count)
                let high = Double(data.peaks[first..<end].max() ?? 0)
                guard high > 0 else { continue }
                let level = Double(data.rms[first..<end].max() ?? 0)
                let x = (Double(i) + 0.5) * size.width / Double(count)
                let outer = radius * pow(high / reference, 0.72)
                let inner = min(outer, radius * pow(level / reference, 0.72))
                peaks.move(to: CGPoint(x: x, y: middle - outer))
                peaks.addLine(to: CGPoint(x: x, y: middle + outer))
                body.move(to: CGPoint(x: x, y: middle - inner))
                body.addLine(to: CGPoint(x: x, y: middle + inner))
            }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            Canvas { context, size in
                guard size.width > 0, size.height > ruler else { return }
                draw(in: &context, size: size)
            }
            .background(LinearGradient(colors: [Color(red: 0.082, green: 0.116, blue: 0.15),
                                                 Color(red: 0.046, green: 0.068, blue: 0.095)],
                                       startPoint: .top, endPoint: .bottom))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.10)).allowsHitTesting(false))
            .contentShape(Rectangle())
            .gesture(gesture(width: width))
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): pointer = point.x
                case .ended: pointer = nil
                }
            }
            .contextMenu {
                Button("Loop Recommended Section") { selectLoop(data.focus) }
                Button("Clear Loop") { selectLoop(nil) }.disabled(loop == nil)
            }
        }
        .help("Click to seek · Drag to loop · Drag either edge to adjust · Double-click to clear")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Source waveform")
        .accessibilityValue(clock(position) + " of " + clock(data.duration))
        .accessibilityAdjustableAction { direction in
            jump(to: position + (direction == .increment ? 1 : -1))
        }
        .accessibilityAction(named: "Loop Recommended Section") { selectLoop(data.focus) }
        .accessibilityAction(named: "Clear Loop") { selectLoop(nil) }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let width = Double(size.width)
        let height = Double(size.height)
        let factor = width / data.duration
        let head = min(width - 0.5, max(0.5, position * factor))
        cache.prepare(data, size: size, ruler: ruler)
        let midline = CGRect(x: 0, y: (height + ruler) / 2, width: width, height: 1)
        context.fill(Path(midline), with: .color(mint.opacity(0.23)))
        drawRuler(in: &context, size: size)
        context.stroke(cache.peaks, with: .color(mint.opacity(0.37)), lineWidth: 1.35)
        context.stroke(cache.body, with: .color(mint.opacity(0.45)), lineWidth: 1.35)
        var played = context
        played.clip(to: Path(CGRect(x: 0, y: ruler, width: head, height: height - ruler)))
        played.stroke(cache.peaks, with: .color(mint.opacity(0.85)), lineWidth: 1.35)
        played.stroke(cache.body, with: .color(Color(red: 0.66, green: 1, blue: 0.89)), lineWidth: 1.35)
        if let range = selection ?? loop {
            let a = max(0, range.lowerBound * factor)
            let b = min(width, range.upperBound * factor)
            let area = CGRect(x: a, y: ruler, width: max(1, b - a), height: height - ruler)
            context.fill(Path(area), with: .color(amber.opacity(0.13)))
            context.fill(Path(CGRect(x: a, y: ruler - 2, width: area.width, height: 3)), with: .color(amber))
            for edge in [a, b] {
                let rect = CGRect(x: min(width - 1.5, max(0, edge - 0.75)), y: ruler, width: 1.5, height: height - ruler)
                context.fill(Path(rect), with: .color(amber))
                let grip = CGRect(x: min(width - 6, max(0, edge - 3)), y: midline.minY - 8, width: 6, height: 16)
                context.fill(Path(roundedRect: grip, cornerRadius: 2), with: .color(amber))
            }
        }
        context.fill(Path(CGRect(x: head - 0.65, y: 14, width: 1.3, height: height - 14)), with: .color(.white))
        var cap = Path()
        cap.move(to: CGPoint(x: head - 4, y: 14))
        cap.addLine(to: CGPoint(x: head + 4, y: 14))
        cap.addLine(to: CGPoint(x: head, y: 21))
        cap.closeSubpath()
        context.fill(cap, with: .color(.white))
        if let pointer {
            let x = max(0, min(width, pointer))
            context.fill(Path(CGRect(x: x, y: ruler, width: 1, height: height - ruler)), with: .color(.white.opacity(0.52)))
            let text = selection.map { clock($0.lowerBound, precise: true) + " – " + clock($0.upperBound, precise: true) }
                ?? clock(x / factor, precise: true)
            let label = context.resolve(Text(text).font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(selection == nil ? .white : amber))
            let length = label.measure(in: size).width + 12
            let rect = CGRect(x: min(width - length, max(0, x - length / 2)), y: 1, width: length, height: 17)
            context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(.black.opacity(0.93)))
            context.draw(label, at: CGPoint(x: rect.midX, y: rect.midY))
        }
    }

    private func drawRuler(in context: inout GraphicsContext, size: CGSize) {
        let target = 72 * data.duration / size.width
        let intervals: [Double] = [0.01, 0.025, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 20, 30, 60, 120, 300, 600, 900, 1800]
        let interval = intervals.first { $0 >= target } ?? ceil(target / 3600) * 3600
        let count = Int(floor(data.duration / interval * 5))
        for index in 0...count {
            let time = Double(index) * interval / 5
            let x = time / data.duration * size.width
            let major = index.isMultiple(of: 5)
            let height = major ? 7.0 : 3.0
            context.fill(Path(CGRect(x: x, y: ruler - height, width: 1, height: height)),
                         with: .color(.white.opacity(major ? 0.31 : 0.16)))
            if major {
                context.fill(Path(CGRect(x: x, y: ruler, width: 1, height: size.height - ruler)),
                             with: .color(.white.opacity(0.055)))
                guard x + (interval < 1 ? 55 : 40) < size.width else { continue }
                let label = Text(clock(time, precise: interval < 1))
                    .font(.system(size: 10, design: .monospaced)).foregroundColor(.white.opacity(0.62))
                context.draw(label, at: CGPoint(x: x + 5, y: 10), anchor: .leading)
            }
        }
    }

    private func clock(_ seconds: Double, precise: Bool = false) -> String {
        let value = Int((max(0, seconds) * 100).rounded())
        let stamp = String(format: "%d:%02d", value / 6000, value / 100 % 60)
        return precise ? stamp + String(format: ".%02d", value % 100) : stamp
    }

    private func gesture(width: Double) -> some Gesture {
        let drag = DragGesture(minimumDistance: 3)
            .updating($selection) { value, state, _ in
                state = Self.loopRange(start: value.startLocation.x, end: value.location.x,
                                       width: width, duration: data.duration, current: loop)
            }
            .onEnded { value in
                selectLoop(Self.loopRange(start: value.startLocation.x, end: value.location.x,
                                          width: width, duration: data.duration, current: loop))
            }
        let tap = SpatialTapGesture().onEnded { value in jump(to: value.location.x / width * data.duration) }
        let clear = TapGesture(count: 2).onEnded { selectLoop(nil) }
        return drag.exclusively(before: clear.exclusively(before: tap))
    }

    private func jump(to time: Double) {
        seek(min(data.duration, max(0, time)))
    }

    nonisolated static func loopRange(start: Double, end: Double, width: Double, duration: Double,
                                     current: Range<Double>?) -> Range<Double> {
        let minimum = min(0.25, duration)
        let scale = duration / width
        let a = max(0, min(duration, start * scale))
        let b = max(0, min(duration, end * scale))
        if let current {
            let left = abs(a - current.lowerBound)
            let right = abs(a - current.upperBound)
            if min(left, right) <= 6 * scale {
                if left < right {
                    return max(0, min(b, current.upperBound - minimum))..<current.upperBound
                }
                return current.lowerBound..<min(duration, max(b, current.lowerBound + minimum))
            }
        }
        if b < a {
            let upper = max(minimum, a)
            return min(b, upper - minimum)..<upper
        }
        let lower = min(duration - minimum, a)
        return lower..<min(duration, max(b, lower + minimum))
    }
}
