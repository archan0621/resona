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
    let insert: ([Int: Int], Int, Int) -> Bool
    let tie: (Int) -> Bool
    let receive: (MIDITake.Event, UUID) -> Void
    @State private var soundingTrack: UUID?
    let dismiss: () -> Void
    @State private var octaveShift = 0
    @State private var velocity = 96
    @State private var sustain = false
    @AppStorage("resona.piano.docked") private var docked = false
    @AppStorage("resona.piano.typing") private var typing = true
    @State private var heldKeys: [UInt16: UInt8] = [:]
    @State private var expression = MIDIExpression()
    @State private var bendSource: MIDIHeldKeys.Origin?
    @State private var modSource: MIDIHeldKeys.Origin?
    @State private var controlSources: [MIDIControlPoint.Kind: MIDIHeldKeys.Origin] = [:]
    @State private var mousePitch: UInt8?
    @State private var audioError: String?
    @State private var autoStep = false
    @State private var rhythm = MIDIStepRhythm()
    @State private var step = MIDIStepInput()

    private var basePitch: Int { 60 + octaveShift * 12 }

    var body: some View {
        VStack(spacing: 0) {
            if visible && docked {
                keyboardPanel.frame(height: 250)
            } else {
                Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        .background {
            if visible {
                MIDIKeyInput(handle: handleKey)
                if !docked {
                    MIDIPianoPanel(title: "\(typing ? "Musical Typing" : "Keyboard") — \(part.title)",
                                   dismiss: dismiss, content: keyboardPanel)
                }
            }
        }
        .onReceive(midi.events) { event in
            let prior = expression
            defer { publishExpression(from: prior) }
            switch event {
            case .message(let origin, let action):
                guard NSApp.isActive, NSApp.keyWindow?.attachedSheet == nil else { return }
                switch action {
                case .note(_, 1...), .pedal(true): guard prepareIfNeeded() else { return }
                case .pitchBend(let value):
                    bendSource = origin
                    expression.bend = value
                case .modulation(let value):
                    modSource = origin
                    expression.modulation = value
                case .controller(let kind, let value):
                    controlSources[kind] = origin
                    expression[kind] = value
                case .resetControllers, .reset:
                    if controlSources[.expression] == origin {
                        expression[.expression] = MIDIControlPoint.Kind.expression.neutral
                        controlSources[.expression] = nil
                    }
                    if bendSource == origin { expression.bend = 0; bendSource = nil }
                    if modSource == origin { expression.modulation = 0; modSource = nil }
                default: break
                }
                if case .reset = action { step.cancel() }
                play(held.route(action, from: origin))
            case .disconnect(let source):
                for (kind, owner) in controlSources where owner.source == source {
                    expression[kind] = kind.neutral
                    controlSources[kind] = nil
                }
                if bendSource?.source == source { expression.bend = 0; bendSource = nil }
                if modSource?.source == source { expression.modulation = 0; modSource = nil }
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
                resetExpression()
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
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Picker("Keyboard Mode", selection: $typing) {
                    Image(systemName: "keyboard").accessibilityLabel("Musical Typing").tag(true)
                    Image(systemName: "pianokeys").accessibilityLabel("Onscreen Keyboard").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 82)
                .help("Switch between computer keys and a three-octave piano")
                MIDIRangeNavigator(octaveShift: $octaveShift, typing: typing, sounding: Set(input.velocities.keys))
                    .frame(maxWidth: 400).frame(height: 26)
                Spacer(minLength: 0)
                Text(input.velocities.isEmpty ? part.title : input.label)
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(input.velocities.isEmpty ? Color.white : accent)
                    .accessibilityLabel(input.velocities.isEmpty ? "Instrument" : "Live Chord")
                    .accessibilityValue(input.velocities.isEmpty ? part.title : input.label)
                Menu { MIDIInputOptions(midi: midi) } label: {
                    Image(systemName: "cable.connector")
                }
                .fixedSize().accessibilityLabel("MIDI Inputs").help("Choose external MIDI ports")
                Button { docked.toggle() } label: {
                    Image(systemName: docked ? "macwindow.on.rectangle" : "rectangle.bottomthird.inset.filled")
                }
                .accessibilityLabel(docked ? "Float Piano" : "Dock Piano")
                .help(docked ? "Open a floating piano window" : "Dock below the editor")
                if docked {
                    Button(action: dismiss) { Image(systemName: "xmark") }
                        .accessibilityLabel("Close Piano").help("Close Piano (Esc)")
                }
            }
            HStack(spacing: 14) {
                Button(action: toggleSustain) {
                    VStack(spacing: 3) {
                        Text("Sustain").font(.caption2.weight(.medium))
                        Text("tab").font(.system(size: 12, weight: .bold, design: .monospaced))
                            .frame(width: 70, height: 25)
                            .background(Color.green.opacity(sustain ? 0.85 : 0.28), in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                .buttonStyle(.plain).accessibilityLabel("Sustain").accessibilityValue(sustain ? "On" : "Off")
                .help("Toggle sustain (Tab)")
                MIDIExpressionControls(expression: Binding(get: { expression }, set: { value in
                    let prior = expression
                    expression = value
                    if prior.modulation != value.modulation { modSource = nil }
                    publishExpression(from: prior)
                }))
                Spacer(minLength: 0)
                adjuster("Octave", value: MIDINote.name(basePitch), keys: ["Z", "X"], color: .orange) {
                    octaveShift = max(-5, min(4, octaveShift + $0))
                }
                adjuster("Velocity", value: String(velocity), keys: ["C", "V"], color: .yellow) {
                    velocity = max(1, min(127, velocity + 8 * $0))
                }
            }
            MIDIKeybed(basePitch: basePitch, typing: typing, pressed: Set(heldKeys.values.map(Int.init)),
                       sounding: Set(input.velocities.keys), onTouch: touch)
                .frame(maxHeight: .infinity)
            HStack(spacing: 8) {
                if let audioError {
                    Label(audioError, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                        .lineLimit(1).help(audioError)
                } else {
                    Text(typing ? "Z X  Octave    C V  Velocity" : "Play lower on a key for more velocity")
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                stepControls.fixedSize()
            }
        }
        .controlSize(.small)
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(LinearGradient(colors: [Color(white: 0.21), panel], startPoint: .top, endPoint: .bottom))
        .environment(\.colorScheme, .dark)
    }

    private func adjuster(_ title: String, value: String, keys: [String], color: Color,
                          change: @escaping (Int) -> Void) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Text(title).foregroundStyle(.secondary)
                Text(value).monospacedDigit()
            }.font(.system(size: 10, weight: .semibold))
            HStack(spacing: 4) {
                ForEach(keys.indices, id: \.self) { i in
                    Button { change(i == 0 ? -1 : 1) } label: {
                        Text(keys[i]).font(.system(size: 12, weight: .bold, design: .monospaced))
                            .frame(width: 35, height: 25)
                            .background(color.opacity(0.3), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title) \(i == 0 ? "Down" : "Up")")
                    .accessibilityValue(value)
                }
            }
        }
    }

    private var stepControls: some View {
        HStack(spacing: 6) {
            Toggle("Step Input", isOn: $autoStep)
                .toggleStyle(.button).tint(.red)
                .help("Write each note or chord when all keys are released")
            MIDIStepRhythmControls(rhythm: $rhythm)
            Button("Tie") {
                if tie(rhythm.advance) {
                    rhythm.didAdvance()
                    audioError = nil
                } else { audioError = "No eligible step at the cursor, or the extension overlaps another note." }
            }
            .disabled(!input.velocities.isEmpty)
            .help("Extend the previous step by one division")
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
        guard canStep, insert(velocities, rhythm.advance, rhythm.duration) else {
            audioError = "Step overlaps a note or exceeds a region or project boundary."
            return false
        }
        rhythm.didAdvance()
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

    private func touch(_ key: Int?, velocity depth: Int) {
        if let previous = mousePitch {
            guard key != Int(previous) else { return }
            mousePitch = nil
            if !heldKeys.values.contains(previous) { lift(previous) }
        }
        if let key, let pitch = UInt8(exactly: key), pitch < 128, sound(pitch, strength: typing ? velocity : depth, pointer: true) {
            mousePitch = pitch
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let prior = expression
        defer { publishExpression(from: prior) }
        let code = event.keyCode
        if event.type == .keyUp {
            if let pitch = heldKeys.removeValue(forKey: code) {
                if mousePitch != pitch, !heldKeys.values.contains(pitch) { lift(pitch) }
                return true
            }
            guard !(event.window?.firstResponder is NSTextView) else { return false }
            return expression.handle(keyCode: code, down: false)
        }
        guard !(event.window?.firstResponder is NSTextView) else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags == .option, code == 36, canStep, !input.velocities.isEmpty {
            if !event.isARepeat, commit(input.velocities) { releaseAll() }
            return true
        }
        guard flags.subtracting(.shift).isEmpty else { return false }
        if flags.contains(.shift) && (code == 40 || code == 48) { return false }
        if event.isARepeat {
            return heldKeys[code] != nil || [6, 7, 8, 9, 18, 19, 48].contains(code) || MIDIExpression.modulationKeys.contains(code)
        }
        if expression.handle(keyCode: code, down: true) {
            if MIDIExpression.modulationKeys.contains(code) { modSource = nil }
            return true
        }
        if let value = MIDIKeybed.pitch(keyCode: code, basePitch: basePitch) {
            let pitch = UInt8(value)
            if heldKeys[code] == nil, sound(pitch, strength: velocity) { heldKeys[code] = pitch }
            return true
        }
        switch code {
        case 48: toggleSustain()
        case 53: dismiss()
        case 6: octaveShift = max(-5, octaveShift - 1)
        case 7: octaveShift = min(4, octaveShift + 1)
        case 8: velocity = max(1, velocity - 8)
        case 9: velocity = min(127, velocity + 8)
        default: return false
        }
        return true
    }

    @discardableResult
    private func play(_ events: [MIDITake.Event], pointer: Bool = false) -> Bool {
        for event in events {
            switch event {
            case .press(let pitch, let velocity):
                do { try piano.noteOn(UInt8(pitch), velocity: UInt8(velocity), pointer: pointer) }
                catch { audioError = error.localizedDescription; return false }
            case .lift(let pitch): piano.noteOff(UInt8(pitch))
            case .pedal(let down): piano.setSustain(down)
            case .control: break
            }
            send(event)
        }
        return true
    }

    private func sound(_ pitch: UInt8, strength: Int, pointer: Bool = false) -> Bool {
        if mousePitch == pitch || heldKeys.values.contains(pitch) { return true }
        guard prepareIfNeeded() else { return false }
        return play(held.route(.note(pitch, UInt8(strength)), from: .local), pointer: pointer)
    }

    private func lift(_ pitch: UInt8) {
        play(held.route(.note(pitch, 0), from: .local))
    }

    private func toggleSustain() {
        sustain.toggle()
        play(held.route(.pedal(sustain), from: .local))
    }

    // Send each transition synchronously, including quick key taps and MIDI
    // bursts that would otherwise be coalesced into a single view update.
    private func publishExpression(from prior: MIDIExpression) {
        guard expression != prior else { return }
        piano.setExpression(expression)
        let track = soundingTrack ?? part.id
        for kind in MIDIControlPoint.Kind.allCases where prior[kind] != expression[kind] {
            receive(.control(kind, expression[kind]), track)
        }
    }

    private func resetExpression() {
        let prior = expression
        expression = MIDIExpression()
        bendSource = nil
        modSource = nil
        controlSources.removeAll()
        publishExpression(from: prior)
    }

    private func releaseAll() {
        resetExpression()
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
