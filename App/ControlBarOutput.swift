import Combine
import SwiftUI

struct ControlBarMeter: Equatable {
    private(set) var live = StereoPeak()
    private(set) var held = StereoPeak()
    var maximum: Float { max(held.left, held.right) }
    var clipped: Bool { maximum >= 1 }

    mutating func sample(_ playback: StereoPeak, _ piano: StereoPeak, _ preview: StereoPeak) {
        // Engines have independent clocks. Measure each side's loudest observed sample.
        live = StereoPeak()
        for source in [playback, piano, preview] {
            if source.left.isFinite { live.left = max(live.left, source.left) }
            if source.right.isFinite { live.right = max(live.right, source.right) }
        }
        held.combine(live)
    }

    mutating func clear() { held = StereoPeak() }

    static func fraction(_ gain: Float) -> CGFloat {
        guard gain.isFinite, gain > 0.001 else { return 0 }
        return CGFloat(min(1, 1 + log10(Double(gain)) / 3))
    }

    static func db(_ gain: Float) -> String {
        guard gain.isFinite, gain > 0 else { return "−∞" }
        return String(format: "%.1f", 20 * log10(Double(gain)))
    }

    static func position(for gain: Float) -> Float {
        gain.isFinite ? cbrt(min(1, max(0, gain))) : 0
    }

    static func volume(at position: Float) -> Float {
        let x = position.isFinite ? min(1, max(0, position)) : 0
        return x * x * x
    }
}

struct ControlBarOutput: View {
    let transport: MIDITransport
    let piano: MIDILivePiano
    let preview: MIDILivePiano
    @Binding var volume: Float
    let showVolume: Bool
    let editing: (Bool) -> Void

    @State private var meter = ControlBarMeter()
    @State private var adjusting = false

    var body: some View {
        VStack(spacing: 1) {
            Button { meter.clear() } label: {
                HStack(spacing: 4) {
                    VStack(spacing: 2) {
                        bar(meter.live.left, meter.held.left)
                        bar(meter.live.right, meter.held.right)
                    }
                    Text(ControlBarMeter.db(adjusting ? volume : meter.maximum))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .foregroundStyle(meter.clipped || adjusting ? Color.white : .green)
                        .frame(width: 35, height: 14)
                        .background(meter.clipped ? Color.red.opacity(0.85) : .clear, in: RoundedRectangle(cornerRadius: 2))
                }
                .padding(.horizontal, 3).frame(height: 18)
                .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear stereo output peaks")
            .accessibilityValue(readout)
            .help("\(readout) · Click to clear peaks and clipping")
            if showVolume {
                Slider(value: Binding(
                    get: { ControlBarMeter.position(for: volume) },
                    set: { volume = ControlBarMeter.volume(at: $0) }
                ), in: 0...1, onEditingChanged: { active in
                    adjusting = active
                    editing(active)
                })
                .controlSize(.mini).frame(height: 16)
                .accessibilityLabel("Output volume")
                .accessibilityValue("\(ControlBarMeter.db(volume)) dB")
                .help("Output volume · \(ControlBarMeter.db(volume)) dB")
                .contextMenu { Button("Reset to 0 dB") { volume = 1 } }
                .onDisappear {
                    if adjusting {
                        adjusting = false
                        editing(false)
                    }
                }
            }
        }
        .frame(width: 110)
        .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in
            var next = meter
            next.sample(transport.levels.master, piano.levels.master, preview.levels.master)
            if next != meter { meter = next }
        }
    }

    private var readout: String {
        let peak = meter.held
        return "L \(ControlBarMeter.db(peak.left)) R \(ControlBarMeter.db(peak.right)) dBFS" +
            (meter.clipped ? " · Clip" : "")
    }

    private func bar(_ live: Float, _ held: Float) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            LinearGradient(stops: [
                .init(color: .green, location: 0.7),
                .init(color: .yellow, location: 0.9),
                .init(color: .red, location: 1)
            ], startPoint: .leading, endPoint: .trailing)
            .mask(alignment: .leading) { Rectangle().frame(width: width * ControlBarMeter.fraction(live)) }
            .background(.white.opacity(0.09))
            if ControlBarMeter.fraction(held) > 0 {
                Rectangle().fill(held >= 1 ? Color.red : .white.opacity(0.8))
                    .frame(width: 1).offset(x: max(0, width * ControlBarMeter.fraction(held) - 1))
            }
        }.frame(height: 5)
    }
}
