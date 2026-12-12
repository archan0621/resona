import AppKit
import SwiftUI

struct LivePianoView: View {
    let accent: Color
    let panel: Color
    let part: MIDITrack

    let visible: Bool
    let midi: MIDIInput
    @State private var held = MIDIHeldKeys()
    @State private var prepared = false
    let piano: MIDILivePiano
    let mix: InstrumentMix
    @Binding var input: ChordInput
    let canStep: Bool
    let insert: ([Int: Int], Int) -> Bool
    let receive: (MIDITake.Event, UUID) -> Void
    @State private var soundingTrack: UUID?
    let dismiss: () -> Void
    @State private var octaveShift = 0
    @State private var velocity = 96
    @State private var sustain = false
    @State private var heldKeys: [String: UInt8] = [:]
    @State private var mousePitch: UInt8?
    @State private var audioError: String?
    @State private var autoStep = false
    @State private var length = 480
    @State private var step = MIDIStepInput()

    private static let whiteKeys = [("A", 0), ("S", 2), ("D", 4), ("F", 5),
                                    ("G", 7), ("H", 9), ("J", 11), ("K", 12), ("L", 14), (";", 16)]
    private static let blackKeys = [("W", 1, 1), ("E", 3, 2), ("T", 6, 4), ("Y", 8, 5),
                                    ("U", 10, 6), ("O", 13, 8), ("P", 15, 9)]

    private static let physicalKeys: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 5: "G", 4: "H", 38: "J", 40: "K", 37: "L", 41: ";",
        13: "W", 14: "E", 17: "T", 16: "Y", 32: "U", 31: "O", 35: "P",
        6: "Z", 7: "X", 8: "C", 9: "V"
    ]

    private var basePitch: Int { 60 + octaveShift * 12 }

    var body: some View {
        VStack(spacing: 0) {
            if visible { keyboardPanel }
            else { Color.clear.frame(height: 0).accessibilityHidden(true) }
        }
        .onReceive(midi.events) { event in
            switch event {
            case .message(let origin, let action):
                guard NSApp.isActive, NSApp.keyWindow?.attachedSheet == nil else { return }
                switch action {
                case .note(_, 1...), .pedal(true): guard prepareIfNeeded() else { return }
                default: break
                }
                if case .reset = action { step.cancel() }
                play(held.route(action, from: origin))
            case .disconnect(let source):
                step.cancel()
                play(held.release(source: source))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            releaseAll()
        }
        .onChange(of: canStep) { if !canStep { autoStep = false } }
        .onChange(of: autoStep) { step.cancel() }
        .onChange(of: visible) {
            if visible { _ = prepareIfNeeded() }
            else {
                autoStep = false
                step.cancel()
                play(held.release(source: 0))
                heldKeys.removeAll()
                mousePitch = nil
                sustain = false
            }
        }
        .onAppear(perform: prepareInstrument)
        .onChange(of: part.id) { prepareInstrument() }
        .onChange(of: part.voice?.id) { prepareInstrument() }
        .onChange(of: mix) { piano.apply(mix) }
        .onDisappear {
            releaseAll()
            piano.close()
            prepared = false
        }
    }

    private var keyboardPanel: some View {
        VStack(spacing: 9) {
            HStack(spacing: 12) {
                Label(part.instrument, systemImage: "pianokeys").font(.headline).lineLimit(1)
                Menu { MIDIInputOptions(midi: midi) } label: {
                    Label("MIDI In", systemImage: "cable.connector")
                }
                .fixedSize()
                .accessibilityLabel("MIDI Inputs")
                .help("Choose external MIDI ports")
                if !part.drums, !input.velocities.isEmpty {
                    Text(input.label).font(.headline).foregroundStyle(accent)
                        .lineLimit(1).accessibilityLabel("Live Chord").accessibilityValue(input.label)
                }
                Spacer(minLength: 0)
                Stepper("Octave C\(basePitch / 12 - 1)", value: $octaveShift, in: -5...4)
                    .help("Lower or raise the octave (Z / X)")
                Stepper("Velocity \(velocity)", value: $velocity, in: 1...127)
                    .help("Lower or raise velocity (C / V)")
                Button {
                    toggleSustain()
                } label: {
                    Label("Sustain", systemImage: sustain ? "pedal.accelerator.fill" : "pedal.accelerator")
                }
                .tint(sustain ? accent : nil)
                .accessibilityValue(sustain ? "On" : "Off")
                .help("Toggle sustain (Tab)")
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Close Piano")
                .help("Close Piano (Esc)")
            }
            .font(.caption)
            .controlSize(.small)
            keyboard.frame(height: 100)
            HStack {
                if let audioError {
                    Label(audioError, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                } else {
                    Text(autoStep ? "Release all keys or lift sustain to enter a step" : "Z / X  Octave    ·    C / V  Velocity    ·    Tab  Sustain")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                stepControls
            }
            .font(.caption)
            .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(panel)
        .overlay(alignment: .top) { Rectangle().fill(accent.opacity(0.4)).frame(height: 1) }
        .background(MIDIKeyInput(handle: handleKey))
    }

    private var stepControls: some View {
        HStack(spacing: 6) {
            Toggle("Step Input", isOn: $autoStep)
                .toggleStyle(.button).tint(.red)
                .help("Write each note or chord when all keys are released")
            Picker("Step Length", selection: $length) {
                Text("1 Bar").tag(1920)
                Text("1/2").tag(960)
                Text("1/4").tag(480)
                Text("1/8").tag(240)
                Text("1/16").tag(120)
                Text("1/32").tag(60)
                Text("1/4T").tag(320)
                Text("1/8T").tag(160)
                Text("1/16T").tag(80)
            }.labelsHidden().frame(width: 72)
            Button("Rest") { commit([:]) }
                .disabled(!input.velocities.isEmpty)
                .help("Advance the playhead by one step")
            Button("Insert") {
                let pitches = input.velocities
                guard !pitches.isEmpty else { return }
                if commit(pitches) { releaseAll() }
            }
            .keyboardShortcut(.return, modifiers: .option)
            .disabled(input.velocities.isEmpty)
            .help("Insert the sounding notes at the playhead (⌥Return)")
        }
        .controlSize(.small)
        .disabled(!canStep)
    }

    @discardableResult
    private func commit(_ velocities: [Int: Int]) -> Bool {
        guard canStep, insert(velocities, length) else {
            audioError = "Step overlaps a note or exceeds the project limit."
            return false
        }
        audioError = nil
        return true
    }

    private func send(_ event: MIDITake.Event) {
        input.receive(event)
        receive(event, soundingTrack ?? part.id)
        if autoStep, canStep, let notes = step.receive(event, sounding: input) {
            commit(notes)
        }
    }

    private func prepareInstrument() {
        releaseAll()
        soundingTrack = part.id
        piano.close()
        prepared = false
        if visible { _ = prepareIfNeeded() }
    }

    private func prepareIfNeeded() -> Bool {
        if prepared { return true }
        do {
            try piano.prepare(part, mix: mix)
            prepared = true
            audioError = nil
            return true
        } catch {
            audioError = error.localizedDescription
            return false
        }
    }

    private var keyboard: some View {
        GeometryReader { geometry in
            let width = geometry.size.width / Double(Self.whiteKeys.count)
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(Self.whiteKeys, id: \.0) { key, semitone in
                        pianoKey(key, semitone: semitone, black: false)
                            .frame(width: width, height: geometry.size.height)
                    }
                }
                ForEach(Self.blackKeys, id: \.0) { key, semitone, boundary in
                    pianoKey(key, semitone: semitone, black: true)
                        .frame(width: width * 0.62, height: geometry.size.height * 0.64)
                        .offset(x: width * (Double(boundary) - 0.31))
                }
            }
        }
    }

    private func pianoKey(_ key: String, semitone: Int, black: Bool) -> some View {
        let pitch = UInt8(basePitch + semitone)
        let pressed = heldKeys.values.contains(pitch) || mousePitch == pitch
        let ringing = input.velocities[Int(pitch)] != nil
        let keyColor = black ? Color(red: 0.08, green: 0.11, blue: 0.16) : Color(white: 0.91)
        return RoundedRectangle(cornerRadius: black ? 5 : 7)
            .fill(pressed ? accent : ringing ? accent.opacity(0.55) : keyColor)
            .overlay(alignment: .bottom) {
                Text(key)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .foregroundStyle(pressed || !black ? Color.black.opacity(0.82) : .white)
                    .padding(.bottom, 9)
            }
            .padding(.horizontal, 1)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard mousePitch == nil else { return }
                    if sound(pitch) { mousePitch = pitch }
                }
                .onEnded { _ in
                    guard let pitch = mousePitch else { return }
                    mousePitch = nil
                    if !heldKeys.values.contains(pitch) { lift(pitch) }
                })
            .accessibilityLabel("\(key), MIDI note \(pitch)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                if sound(pitch), !heldKeys.values.contains(pitch), mousePitch != pitch {
                    lift(pitch)
                }
            }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let key = Self.physicalKeys[event.keyCode]
        if event.type == .keyUp, let key, let pitch = heldKeys.removeValue(forKey: key) {
            if mousePitch != pitch, !heldKeys.values.contains(pitch) { lift(pitch) }
            return true
        }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              !(event.window?.firstResponder is NSTextView) else { return false }

        if key == "K", event.modifierFlags.contains(.shift) { return false }
        let began = event.type == .keyDown && !event.isARepeat
        if event.keyCode == 48 {
            guard !event.modifierFlags.contains(.shift) else { return false }
            if began { toggleSustain() }
            return true
        }
        if event.keyCode == 53, began {
            dismiss()
            return true
        }
        guard let key else { return false }
        let semitone = Self.whiteKeys.first { $0.0 == key }?.1
            ?? Self.blackKeys.first { $0.0 == key }?.1
        if let semitone {
            if began, heldKeys[key] == nil {
                let pitch = UInt8(basePitch + semitone)
                if sound(pitch) { heldKeys[key] = pitch }
            }
            return true
        }
        if began {
            switch key {
            case "Z": octaveShift = max(-5, octaveShift - 1)
            case "X": octaveShift = min(4, octaveShift + 1)
            case "C": velocity = max(1, velocity - 8)
            case "V": velocity = min(127, velocity + 8)
            default: break
            }
        }
        return true
    }

    @discardableResult
    private func play(_ events: [MIDITake.Event]) -> Bool {
        for event in events {
            switch event {
            case .press(let pitch, let velocity):
                do { try piano.noteOn(UInt8(pitch), velocity: UInt8(velocity)) }
                catch { audioError = error.localizedDescription; return false }
            case .lift(let pitch): piano.noteOff(UInt8(pitch))
            case .pedal(let down): piano.setSustain(down)
            }
            send(event)
        }
        return true
    }

    private func sound(_ pitch: UInt8) -> Bool {
        if mousePitch == pitch || heldKeys.values.contains(pitch) { return true }
        guard prepareIfNeeded() else { return false }
        return play(held.route(.note(pitch, UInt8(velocity)), from: .local))
    }

    private func lift(_ pitch: UInt8) {
        play(held.route(.note(pitch, 0), from: .local))
    }

    private func toggleSustain() {
        sustain.toggle()
        play(held.route(.pedal(sustain), from: .local))
    }

    private func releaseAll() {
        step.cancel()
        play(held.release())
        piano.silence()
        heldKeys.removeAll()
        mousePitch = nil
        sustain = false
    }
}


struct MIDIKeyInput: NSViewRepresentable {
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) {
            [weak view, weak coordinator] event in
            guard let view, !view.isHiddenOrHasHiddenAncestor,
                  let window = view.window, window.isKeyWindow, event.window === window else { return event }
            return coordinator?.handle(event) == true ? nil : event
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.handle = handle
    }

    func makeCoordinator() -> Coordinator { Coordinator(handle: handle) }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }

    final class Coordinator {
        var monitor: Any?
        var handle: (NSEvent) -> Bool

        init(handle: @escaping (NSEvent) -> Bool) { self.handle = handle }
    }
}

struct MIDIInputOptions: View {
    @ObservedObject var midi: MIDIInput

    var body: some View {
        Section("MIDI Inputs") {
            if let error = midi.error { Text(error) }
            if midi.sources.isEmpty { Text("No MIDI devices connected") }
            ForEach(midi.sources) { source in
                Toggle(source.name, isOn: Binding(
                    get: { midi.connected.contains(source.id) },
                    set: { midi.enable(source, $0) }))
            }
            Button("Refresh MIDI Inputs") { midi.start() }
        }
    }
}
