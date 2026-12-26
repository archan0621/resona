import AVFoundation
import SwiftUI

struct ChannelEffects: Codable, Equatable, Sendable {
    enum Space: String, CaseIterable, Codable, Sendable {
        case room = "Room", chamber = "Chamber", hall = "Hall", cathedral = "Cathedral", plate = "Plate"

        var preset: AVAudioUnitReverbPreset {
            switch self {
            case .room: .smallRoom
            case .chamber: .mediumChamber
            case .hall: .largeHall
            case .cathedral: .cathedral
            case .plate: .plate
            }
        }
    }

    var bypassed = false
    var delayMix: Float = 0
    var milliseconds: Double = 250
    var feedback: Float = 28
    var lowPass: Float = 8000
    var reverbMix: Float = 0
    var space: Space = .hall

    var valid: Bool {
        (0...100).contains(delayMix) && (1...2000).contains(milliseconds) &&
        (0...90).contains(feedback) && (100...20000).contains(lowPass) && (0...100).contains(reverbMix)
    }

    var active: Bool { valid && !bypassed && (delayMix > 0 || reverbMix > 0) }
}

extension MIDIComposition {
    var hasChannelEffects: Bool {
        outputEQ?.hasEffects == true || tracks.contains { $0.equalizer?.hasEffects == true }
            || stems.contains { $0.equalizer?.hasEffects == true }
    }
}

/// Keep both inserts in place for live mix changes without reconnecting the sampler.
final class ChannelAmbience {
    let delay = AVAudioUnitDelay()
    let reverb = AVAudioUnitReverb()
    private var loaded: ChannelEffects.Space?

    init() {
        delay.bypass = true
        reverb.bypass = true
    }

    func update(_ settings: ChannelEffects?) {
        if let fx = settings, fx.active, fx.delayMix > 0 {
            delay.delayTime = fx.milliseconds / 1000
            delay.feedback = fx.feedback
            delay.lowPassCutoff = fx.lowPass
            delay.wetDryMix = fx.delayMix
            delay.bypass = false
        } else if !delay.bypass {
            delay.bypass = true
            delay.reset()
        }
        if let fx = settings, fx.active, fx.reverbMix > 0 {
            if loaded != fx.space {
                reverb.loadFactoryPreset(fx.space.preset)
                loaded = fx.space
            }
            reverb.wetDryMix = fx.reverbMix
            reverb.bypass = false
        } else if !reverb.bypass {
            reverb.bypass = true
            reverb.reset()
        }
    }
}

struct ChannelEffectsSlot: View {
    let title: String
    @Binding var eq: ChannelEQ?
    let editing: (Bool) -> Void
    @State private var open = false
    @State private var adjusting = false

    private var settings: Binding<ChannelEffects> {
        Binding(get: { eq?.effects ?? ChannelEffects() }, set: { next in
            var channel = eq ?? ChannelEQ()
            channel.effects = next == ChannelEffects() ? nil : next
            eq = channel == ChannelEQ() ? nil : channel
        })
    }

    private var fx: ChannelEffects { settings.wrappedValue }

    private var enabled: Bool { fx.active || eq?.audioUnit != nil }

    var body: some View {
        Button { open = true } label: {
            Text("FX").fontWeight(.bold)
                .foregroundStyle(enabled ? Color.mint : Color.secondary)
                .frame(width: 25, height: 24)
                .background(enabled ? .mint.opacity(0.16) : .black.opacity(0.45), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .help("Delay and reverb · Right-click to bypass or reset")
        .accessibilityLabel("\(title) Delay and Reverb")
        .accessibilityValue(enabled ? "On" : "Off")
        .contextMenu {
            Button(fx.bypassed ? "Enable Delay and Reverb" : "Bypass Delay and Reverb") { settings.wrappedValue.bypassed.toggle() }
                .disabled(eq?.effects == nil)
            Button("Reset Delay and Reverb") { settings.wrappedValue = ChannelEffects() }.disabled(eq?.effects == nil)
        }
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button { settings.wrappedValue.bypassed.toggle() } label: { Image(systemName: "power") }
                        .foregroundStyle(fx.bypassed ? Color.secondary : Color.mint)
                        .help("Bypass both effects").accessibilityLabel("Effects Power")
                        .accessibilityValue(fx.bypassed ? "Off" : "On")
                    Text(title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Reset") { settings.wrappedValue = ChannelEffects() }
                    Button { open = false } label: { Image(systemName: "xmark") }.accessibilityLabel("Close Effects")
                }
                Divider()
                Text("Delay").font(.headline)
                row("Delay mix", settings.delayMix, 0...100, "%")
                row("Time", settings.milliseconds, 1...2000, " ms")
                row("Feedback", settings.feedback, 0...90, "%")
                row("High cut", settings.lowPass, 100...20000, " Hz", step: 100)
                Divider()
                HStack {
                    Text("Reverb").font(.headline)
                    Spacer()
                    Picker("Space", selection: settings.space) {
                        ForEach(ChannelEffects.Space.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.fixedSize()
                }
                row("Reverb mix", settings.reverbMix, 0...100, "%")
                Text(fx.bypassed ? "Delay and reverb bypassed" : "Signal flow   EQ  →  Delay  →  Reverb  →  Insert")
                    .font(.caption).foregroundStyle(fx.bypassed ? Color.orange : Color.secondary)
                Divider()
                HostedEffectPicker(value: $eq)
            }
            .frame(width: 346).padding(16).font(.callout).controlSize(.small).tint(.mint)
            .environment(\.colorScheme, .dark)
            .onDisappear { if adjusting { adjusting = false; editing(false) } }
        }
    }

    private func row<Value: BinaryFloatingPoint>(_ name: String, _ binding: Binding<Value>,
                                                _ limits: ClosedRange<Value>, _ unit: String,
                                                step: Value.Stride = 1) -> some View where Value.Stride: BinaryFloatingPoint {
        HStack {
            Text(name).frame(width: 74, alignment: .leading)
            Slider(value: binding, in: limits, step: step) { started in
                adjusting = started
                editing(started)
            }
            .accessibilityLabel(name)
            Text(String(Int(binding.wrappedValue.rounded())) + unit)
                .monospacedDigit().frame(width: 70, alignment: .trailing)
        }
    }
}
