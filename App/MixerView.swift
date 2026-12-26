import Combine
import SwiftUI

struct MixerView: View {
    @Binding var song: MIDIComposition
    @ObservedObject var transport: MIDITransport
    let piano: MIDILivePiano
    let preview: MIDILivePiano
    @State private var monitored = [UUID: StereoPeak]()
    @State private var output = StereoPeak()
    let editing: (Bool) -> Void
    let activate: (Int) -> Void
    let openEQ: (EQTarget) -> Void
    let close: () -> Void
    @State private var filter = Filter.all
    @State private var audioFocus: UUID?

    // Separate engines run on different clocks. Display the largest observed peak per side.
    private func combinedPeak(_ id: UUID?) -> StereoPeak {
        var result = id.map { transport.levels.tracks[$0] ?? StereoPeak() } ?? transport.levels.master
        result.combine(id.map { monitored[$0] ?? StereoPeak() } ?? output)
        return result
    }

    private enum Filter: String, CaseIterable { case all = "All", instruments = "Instruments", audio = "Audio" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.plain).help("Close Mixer (X)")
                Text("Mixer").fontWeight(.semibold)
                Spacer()
                Picker("Channels", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 200)
                Spacer()
                Button("Clear Solo") {
                    var next = song
                    for i in next.tracks.indices { next.tracks[i].solo = false }
                    for i in next.stems.indices { next.stems[i].solo = false }
                    song = next
                }.disabled(!song.soloing)
            }
            .font(.caption).controlSize(.small).padding(.horizontal, 10).frame(height: 29)
            .background(.white.opacity(0.07))
            Divider()
            HStack(spacing: 0) {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        if filter != .audio {
                            ForEach($song.tracks) { $part in
                                let index = song.tracks.firstIndex { $0.id == part.id } ?? 0
                                MixerStrip(title: part.title, number: index + 1, icon: "pianokeys", color: .mint,
                                           active: audioFocus == nil && song.active == index,
                                           eq: $part.equalizer, openEQ: { openEQ(.track(part.id)) },
                                           volume: $part.volume, pan: $part.pan, muted: $part.muted, solo: $part.solo,
                                           peak: combinedPeak(part.id), editing: editing) {
                                    audioFocus = nil
                                    activate(index)
                                }
                            }
                        }
                        if filter != .instruments {
                            ForEach($song.stems) { $stem in
                                let index = song.stems.firstIndex { $0.id == stem.id } ?? 0
                                MixerStrip(title: stem.name, number: song.tracks.count + index + 1, icon: "waveform",
                                           color: .cyan, active: audioFocus == stem.id,
                                           eq: $stem.equalizer, openEQ: { openEQ(.track(stem.id)) },
                                           volume: $stem.volume, pan: $stem.pan, muted: $stem.muted, solo: $stem.solo,
                                           peak: transport.levels.tracks[stem.id] ?? StereoPeak(), editing: editing) {
                                    audioFocus = stem.id
                                }
                            }
                        }
                        if filter == .audio && song.stems.isEmpty {
                            Text("Import Audio Files…    ⇧⌘I").foregroundStyle(.secondary).padding()
                        }
                    }.padding(.leading, 6)
                }
                Divider()
                MixerStrip(title: "Stereo Out", number: nil, icon: "speaker.wave.2.fill", color: .orange, active: false,
                           eq: $song.outputEQ, openEQ: { openEQ(.output) },
                           volume: $song.outputVolume, pan: nil, muted: nil, solo: nil,
                           peak: combinedPeak(nil), editing: editing, select: {})
            }
            .font(.system(size: 10, weight: .medium))
        }
        .background(Color(white: 0.105))
        .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in
            var next = [UUID: StereoPeak]()
            var master = StereoPeak()
            for source in [piano, preview] {
                source.levels.update()
                for (id, peak) in source.levels.tracks { next[id, default: StereoPeak()].combine(peak) }
                master.combine(source.levels.master)
            }
            if monitored != next { monitored = next }
            if output != master { output = master }
        }
        .onChange(of: song.current.id) { audioFocus = nil }
        .onChange(of: song.stems.count) { audioFocus = nil }
    }
}

private struct MixerStrip: View {
    let title: String
    let number: Int?
    let icon: String
    let color: Color
    let active: Bool
    @Binding var eq: ChannelEQ?
    let openEQ: () -> Void
    @Binding var volume: Float
    let pan: Binding<Float>?
    let muted: Binding<Bool>?
    let solo: Binding<Bool>?
    let peak: StereoPeak
    let editing: (Bool) -> Void
    let select: () -> Void
    @State private var panStart: Float?
    @State private var holding: Float = 0
    @State private var dragging = false
    private var current: Float { max(peak.left, peak.right) }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: icon).foregroundStyle(color)
                Text(number.map { "Ch \($0)" } ?? "Output")
            }
            .frame(maxWidth: .infinity).frame(height: 17)
            .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 4))
            HStack(spacing: 3) {
                ChannelEQSlot(title: title, value: $eq, open: openEQ)
                ChannelEffectsSlot(title: title, eq: $eq, editing: editing)
            }
            Group {
                if let pan { knob(pan) }
                else { Image(systemName: "hifispeaker.2.fill").font(.title3).foregroundStyle(.secondary) }
            }.frame(height: 31)
            HStack(spacing: 2) {
                Text(db(volume)).frame(maxWidth: .infinity)
                Button(db(holding)) { holding = current }
                    .buttonStyle(.plain).foregroundStyle(holding >= 1 ? .red : .green)
                    .help("Peak level in dBFS · Click to clear")
                    .frame(maxWidth: .infinity)
            }
            .monospacedDigit().frame(height: 16).background(.black.opacity(0.48), in: RoundedRectangle(cornerRadius: 3))
            HStack(spacing: 4) {
                fader
                meter
            }.padding(.horizontal, 5)
            HStack(spacing: 3) {
                if let muted, let solo {
                    Toggle("M", isOn: muted).tint(.blue).help("Mute \(title)")
                    Toggle("S", isOn: solo).tint(.yellow).help("Solo \(title)")
                } else {
                    Button("0 dB") { volume = 1 }.help("Reset output gain")
                }
            }.toggleStyle(.button).controlSize(.small).frame(height: 20)
            Text(title).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity).frame(height: 21)
                .background(color.opacity(active ? 0.47 : 0.19), in: RoundedRectangle(cornerRadius: 3))
                .help(title)
        }
        .padding(6).frame(width: 91)
        .background(Color(white: active ? 0.27 : 0.18))
        .overlay(alignment: .trailing) { Divider() }
        .overlay(alignment: .bottom) { color.frame(height: 3) }
        .onTapGesture(perform: select)
        .onChange(of: current) { holding = max(holding, current) }
        .onDisappear {
            if dragging || panStart != nil { editing(false) }
        }
    }

    private func db(_ gain: Float) -> String {
        gain > 0.0001 ? String(format: "%.1f", 20 * log10(gain)) : "−∞"
    }

    private func knob(_ pan: Binding<Float>) -> some View {
        let value = pan.wrappedValue
        let label = abs(value) < 0.01 ? "C" : String(format: "%+.0f", value * 100)
        return ZStack {
            Circle().stroke(.black.opacity(0.55), lineWidth: 2)
            Circle().fill(LinearGradient(colors: [Color(white: 0.41), Color(white: 0.15)], startPoint: .top, endPoint: .bottom))
            Capsule().fill(color).frame(width: 2, height: 6).offset(y: -12)
                .rotationEffect(.degrees(Double(value) * 140))
            Text(label).font(.system(size: 9, weight: .semibold)).monospacedDigit()
        }
        .frame(width: 30, height: 30)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { event in
            if panStart == nil { panStart = value; editing(true) }
            let delta = Float(event.translation.width - event.translation.height) / 90
            pan.wrappedValue = min(1, max(-1, (panStart ?? value) + delta))
        }.onEnded { _ in panStart = nil; editing(false) })
        .onTapGesture(count: 2) { pan.wrappedValue = 0 }
        .help("Pan · Drag to adjust · Double-click to center")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) Pan").accessibilityValue(label)
        .accessibilityAdjustableAction { direction in
            pan.wrappedValue = min(1, max(-1, value + (direction == .increment ? 0.05 : -0.05)))
        }
    }

    private var fader: some View {
        GeometryReader { proxy in
            let travel = max(1, proxy.size.height - 18)
            ZStack(alignment: .topLeading) {
                Capsule().fill(.black.opacity(0.78)).frame(width: 5, height: travel).offset(x: 11, y: 9)
                ForEach([0, 6, 12, 24, 48], id: \.self) { db in
                    Text(db == 0 ? "0" : "−\(db)").font(.system(size: 8)).foregroundStyle(.secondary)
                        .offset(x: 28, y: 4 + travel * (1 - pow(10, -Double(db) / 60)))
                }
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(colors: [.gray, .white, .gray], startPoint: .top, endPoint: .bottom))
                    .frame(width: 25, height: 18)
                    .overlay(Rectangle().fill(.black).frame(height: 2))
                    .shadow(radius: 2, y: 2)
                    .offset(x: 1, y: travel * (1 - cbrt(Double(volume))))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { event in
                if !dragging { dragging = true; editing(true) }
                let value = max(0, min(1, 1 - (event.location.y - 9) / travel))
                volume = Float(value * value * value)
            }.onEnded { _ in dragging = false; editing(false) })
            .onTapGesture(count: 2) { volume = 1 }
        }
        .help("Volume · Drag up or down · Double-click for 0 dB")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) Volume").accessibilityValue(db(volume) + " dB")
        .accessibilityAdjustableAction { direction in
            volume = min(1, max(0, volume + (direction == .increment ? 0.02 : -0.02)))
        }
    }

    private var meter: some View {
        HStack(spacing: 2) {
            ForEach(0..<2, id: \.self) { channel in
                let level = channel == 0 ? peak.left : peak.right
                LinearGradient(stops: [
                    .init(color: .green, location: 0), .init(color: .green, location: 0.68),
                    .init(color: .yellow, location: 0.88), .init(color: .red, location: 1)
                ], startPoint: .bottom, endPoint: .top)
                .mask(alignment: .bottom) {
                    Rectangle().scaleEffect(x: 1, y: min(1, cbrt(Double(level))), anchor: .bottom)
                }
                .background(.black.opacity(0.7))
            }
        }.frame(width: 16).padding(.vertical, 9)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) Level")
        .accessibilityValue("L \(db(peak.left)) R \(db(peak.right)) dBFS")
    }
}
