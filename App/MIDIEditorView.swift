import Combine
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

struct MIDIEditorView: View {
    private static let storageKey = "resona.midi.composition"
    private static let rowHeight = 20.0
    private static let rulerHeight = 28.0
    private static let lowestPitch = 48
    private static let highestPitch = 84

    @State private var composition: MIDIComposition = {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode(MIDIComposition.self, from: data) else {
            return MIDIComposition()
        }
        return saved
    }()
    @State private var selectedNote: UUID?
    @State private var drag: NoteDrag?
    @State private var midiExport: MIDIExport?
    @State private var wavExport: MasteredWav?
    @State private var exportingMIDI = false
    @State private var exportingWAV = false
    @State private var rendering = false
    @State private var errorMessage: String?
    @State private var showsInspector = true
    @State private var isFocused = false
    @State private var beatWidth = 36.0
    @State private var snapTicks = MIDIComposition.gridTicks
    @StateObject private var transport = MIDITransport()

    private let surface = Color(red: 0.13, green: 0.14, blue: 0.16)
    private let panel = Color(red: 0.18, green: 0.19, blue: 0.21)
    private let accent = Color(red: 0.55, green: 0.82, blue: 0.38)

    private var gridWidth: Double { Double(composition.bars * 4) * beatWidth }
    private var gridHeight: Double {
        Self.rulerHeight + Double(Self.highestPitch - Self.lowestPitch + 1) * Self.rowHeight
    }
    private var selectedIndex: Int? {
        composition.notes.firstIndex { $0.id == selectedNote }
    }
    private var minimumBars: Int {
        let lastTick = composition.notes.map { $0.startTick + $0.durationTicks }.max() ?? 0
        return max(1, (lastTick + 4 * MIDIComposition.ticksPerBeat - 1) / (4 * MIDIComposition.ticksPerBeat))
    }

    var body: some View {
        VStack(spacing: 0) {
            transportBar
            if isFocused {
                editorArea
            } else {
                VSplitView {
                    trackArea.frame(minHeight: 150)
                    editorArea.frame(minHeight: 260)
                }
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
        }
        .background(surface)
        .foregroundStyle(.white)
        .frame(minWidth: 740, minHeight: 520)
        .onChange(of: composition) { _, value in
            if let data = try? JSONEncoder().encode(value) {
                UserDefaults.standard.set(data, forKey: Self.storageKey)
            }
            transport.stop()
        }
        .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in
            transport.update()
        }
        .onDisappear { transport.stop() }
        .onDeleteCommand { deleteSelected() }
        .fileExporter(isPresented: $exportingMIDI, item: midiExport,
                      contentTypes: [.midi], defaultFilename: "Resona MIDI") { result in
            midiExport = nil
            if case let .failure(error) = result { errorMessage = error.localizedDescription }
        }
        .fileExporter(isPresented: $exportingWAV, item: wavExport,
                      contentTypes: [.wav], defaultFilename: "Resona MIDI.wav") { result in
            wavExport = nil
            if case let .failure(error) = result { errorMessage = error.localizedDescription }
        }
    }

    private var editorArea: some View {
        HStack(spacing: 0) {
            if showsInspector && !isFocused { inspector }
            VStack(spacing: 0) {
                editorBar
                pianoRoll
                statusBar
            }
        }
    }

    private var transportBar: some View {
        HStack(spacing: 9) {
            Text("RESONA")
                .font(.caption.bold())
                .tracking(2)
                .foregroundStyle(accent)
            Text("MIDI")
                .font(.headline)
            Spacer(minLength: 4)
            Button {
                if transport.isPlaying { transport.stop() } else { play() }
            } label: {
                Label(transport.isPlaying ? "Stop" : "Play",
                      systemImage: transport.isPlaying ? "stop.fill" : "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(accent)
            .keyboardShortcut(.space, modifiers: [])
            .disabled(composition.notes.isEmpty || rendering)
            Text(playheadLabel)
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .frame(width: 86)
                .contentTransition(.numericText())
            Stepper("\(composition.bpm) BPM", value: $composition.bpm, in: 40...240)
                .fixedSize()
            Text("4/4")
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Menu {
                Button("MIDI File…", action: exportMIDI)
                Button("Audio WAV…", action: exportWAV)
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .disabled(composition.notes.isEmpty || rendering)
            Button {
                showsInspector.toggle()
            } label: {
                Image(systemName: "sidebar.left")
            }
            .help("Toggle Inspector")
            Button {
                isFocused.toggle()
            } label: {
                Image(systemName: isFocused ? "arrow.down.right.and.arrow.up.left" : "viewfinder")
            }
            .accessibilityLabel(isFocused ? "Show Track Area" : "Focus Piano Roll")
            .help(isFocused ? "Show Track Area" : "Focus Piano Roll")
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .frame(height: 54)
        .background(panel)
    }

    private var playheadLabel: String {
        let beat = Int(transport.position * Double(composition.bpm) / 60)
        return String(format: "%03d . %d", beat / 4 + 1, beat % 4 + 1)
    }

    private var trackArea: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("TRACKS")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                Label("Grand Piano", systemImage: "pianokeys")
                    .font(.callout.weight(.medium))
            }
            .frame(width: 210, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .padding(.leading, 12)
            .background(panel)
            Rectangle().fill(.white.opacity(0.15)).frame(width: 1)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("1")
                    Spacer()
                    Text("\(composition.bars) bars")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                RoundedRectangle(cornerRadius: 5)
                    .fill(accent.opacity(0.75))
                    .overlay(alignment: .leading) {
                        Text("  MIDI Region  •  \(composition.notes.count) notes")
                            .font(.caption.bold())
                            .foregroundStyle(.black.opacity(0.8))
                    }
                    .frame(height: 38)
            }
            .padding(.horizontal, 12)
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(surface)
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.13)).frame(height: 1) }
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("INSPECTOR")
                .font(.caption2.bold())
                .tracking(1.5)
                .foregroundStyle(.secondary)
            Text(selectedIndex == nil ? "MIDI Region" : "Selected Note")
                .font(.headline)
            Divider()
            Stepper("Bars  \(composition.bars)", value: $composition.bars, in: minimumBars...64)
            LabeledContent("Time signature", value: "4/4")
            LabeledContent("Instrument", value: "Grand Piano")
            if let index = selectedIndex {
                Divider()
                LabeledContent("Pitch", value: noteName(composition.notes[index].pitch))
                LabeledContent("Position", value: beatPosition(composition.notes[index].startTick))
                LabeledContent("Length", value: beatLength(composition.notes[index].durationTicks))
                VStack(alignment: .leading) {
                    Text("Velocity  \(composition.notes[index].velocity)")
                    Slider(value: Binding(
                        get: { Double(composition.notes[index].velocity) },
                        set: { composition.notes[index].velocity = Int($0) }), in: 1...127)
                        .tint(accent)
                }
                Button("Delete Note", action: deleteSelected)
                    .disabled(rendering)
            } else {
                Text("Select a note to edit its velocity.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .font(.callout)
        .padding(16)
        .frame(width: 222)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(panel)
        .overlay(alignment: .trailing) { Rectangle().fill(.white.opacity(0.13)).frame(width: 1) }
    }

    private var editorBar: some View {
        HStack(spacing: 14) {
            Text("PIANO ROLL")
                .font(.caption.bold())
                .tracking(1)
            Text("Grand Piano")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text("Snap")
                .foregroundStyle(.secondary)
            Picker("Snap", selection: $snapTicks) {
                Text("1/4").tag(480)
                Text("1/8").tag(240)
                Text("1/16").tag(120)
            }
            .labelsHidden()
            .frame(width: 90)
            Image(systemName: "minus.magnifyingglass")
                .foregroundStyle(.secondary)
            Slider(value: $beatWidth, in: 24...64)
                .frame(width: 105)
                .tint(accent)
                .help("Horizontal Zoom")
            Image(systemName: "plus.magnifyingglass")
                .foregroundStyle(.secondary)
        }
        .font(.caption)
        .controlSize(.small)
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(panel.opacity(0.75))
    }

    private var pianoRoll: some View {
        ScrollView(.vertical) {
            HStack(alignment: .top, spacing: 0) {
                pitchLabels
                ScrollView(.horizontal) {
                    Canvas { context, _ in drawGrid(in: &context) }
                        .frame(width: gridWidth, height: gridHeight)
                        .contentShape(Rectangle())
                        .gesture(noteGesture)
                        .overlay {
                            if composition.notes.isEmpty {
                                Text("Click the grid to add your first note")
                                    .font(.callout)
                                    .foregroundStyle(.white.opacity(0.5))
                                    .allowsHitTesting(false)
                            }
                        }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.105, green: 0.11, blue: 0.12))
    }

    private var statusBar: some View {
        HStack {
            Text("Click to add · Drag to move · Drag edge to resize · Delete to remove")
                .lineLimit(1)
            Spacer()
            if rendering { ProgressView().controlSize(.small); Text("Rendering WAV…") }
            Text("\(composition.notes.count) notes")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(panel)
    }

    private func beatPosition(_ tick: Int) -> String {
        let beat = tick / MIDIComposition.ticksPerBeat
        return "\(beat / 4 + 1).\(beat % 4 + 1)"
    }

    private func beatLength(_ ticks: Int) -> String {
        String(format: "%.2f beats", Double(ticks) / Double(MIDIComposition.ticksPerBeat))
    }

    private var pitchLabels: some View {
        VStack(spacing: 0) {
            Text("KEY")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 52, height: Self.rulerHeight)
                .background(panel)
            ForEach((Self.lowestPitch...Self.highestPitch).reversed(), id: \.self) { pitch in
                ZStack(alignment: .trailing) {
                    Rectangle().fill(Color(red: 0.86, green: 0.87, blue: 0.88))
                    if [1, 3, 6, 8, 10].contains(pitch % 12) {
                        Rectangle().fill(Color(red: 0.12, green: 0.13, blue: 0.14))
                            .frame(width: 29)
                    }
                    if pitch % 12 == 0 {
                        Text(noteName(pitch))
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.black)
                            .padding(.trailing, 3)
                    }
                }
                .frame(width: 52, height: Self.rowHeight)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(.black.opacity(0.15)).frame(height: 1)
                }
            }
        }
    }

    private func drawGrid(in context: inout GraphicsContext) {
        context.fill(Path(CGRect(x: 0, y: 0, width: gridWidth, height: gridHeight)),
                     with: .color(Color(red: 0.105, green: 0.11, blue: 0.12)))
        context.fill(Path(CGRect(x: 0, y: 0, width: gridWidth, height: Self.rulerHeight)),
                     with: .color(panel))
        for pitch in Self.lowestPitch...Self.highestPitch {
            let y = Self.rulerHeight + Double(Self.highestPitch - pitch) * Self.rowHeight
            let rectangle = CGRect(x: 0, y: y, width: gridWidth, height: Self.rowHeight)
            if [1, 3, 6, 8, 10].contains(pitch % 12) {
                context.fill(Path(rectangle), with: .color(.black.opacity(0.22)))
            } else if pitch % 12 == 0 {
                context.fill(Path(rectangle), with: .color(.white.opacity(0.035)))
            }
            context.stroke(Path(CGRect(x: 0, y: y, width: gridWidth, height: 0.5)),
                           with: .color(.white.opacity(0.08)))
        }
        let stepsPerBeat = MIDIComposition.ticksPerBeat / snapTicks
        for step in 0...(composition.bars * 4 * stepsPerBeat) {
            let x = Double(step) / Double(stepsPerBeat) * beatWidth
            let isBar = step.isMultiple(of: stepsPerBeat * 4)
            let isBeat = step.isMultiple(of: stepsPerBeat)
            let strength = isBar ? 0.4 : (isBeat ? 0.18 : 0.07)
            context.stroke(Path(CGRect(x: x, y: Self.rulerHeight, width: 0.5,
                                       height: gridHeight - Self.rulerHeight)),
                           with: .color(.white.opacity(strength)))
            if isBar && step < composition.bars * 4 * stepsPerBeat {
                let label = Text("\(step / (stepsPerBeat * 4) + 1)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.72))
                context.draw(label, at: CGPoint(x: x + 7, y: 13), anchor: .leading)
            }
        }
        for note in composition.notes {
            let rectangle = noteRect(note).insetBy(dx: 1, dy: 2)
            let intensity = 0.45 + Double(note.velocity) / 127 * 0.5
            context.fill(Path(roundedRect: rectangle, cornerRadius: 3),
                         with: .color(note.id == selectedNote ? .orange : accent.opacity(intensity)))
            context.stroke(Path(roundedRect: rectangle, cornerRadius: 3),
                           with: .color(.white.opacity(note.id == selectedNote ? 0.9 : 0.35)), lineWidth: 1)
            if rectangle.width > 12 {
                context.stroke(Path(CGRect(x: rectangle.minX + 5, y: rectangle.midY,
                                           width: min(12, rectangle.width - 8), height: 0.5)),
                               with: .color(.white.opacity(0.7)))
            }
        }
        if transport.isPlaying {
            let x = transport.position * Double(composition.bpm) / 60 * beatWidth
            context.stroke(Path(CGRect(x: x, y: 0, width: 2, height: gridHeight)),
                           with: .color(.white))
        }
    }

    private var noteGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if drag == nil { beginDrag(at: value.startLocation) }
                guard let drag, let index = composition.notes.firstIndex(where: { $0.id == drag.note.id }) else { return }
                let dx = Int(((value.location.x - drag.origin.x) / beatWidth *
                              Double(MIDIComposition.ticksPerBeat) / Double(snapTicks)).rounded())
                if drag.resizing {
                    composition.notes[index].durationTicks = max(snapTicks,
                        drag.note.durationTicks + dx * snapTicks)
                } else {
                    let dy = Int(((value.location.y - drag.origin.y) / Self.rowHeight).rounded())
                    composition.notes[index].startTick = max(0, min(composition.bars * 4 * MIDIComposition.ticksPerBeat - snapTicks,
                        drag.note.startTick + dx * snapTicks))
                    composition.notes[index].pitch = max(Self.lowestPitch, min(Self.highestPitch, drag.note.pitch - dy))
                    composition.notes[index].durationTicks = drag.note.durationTicks
                }
                let remaining = composition.bars * 4 * MIDIComposition.ticksPerBeat - composition.notes[index].startTick
                composition.notes[index].durationTicks = min(composition.notes[index].durationTicks, remaining)
            }
            .onEnded { _ in drag = nil }
    }

    private func beginDrag(at point: CGPoint) {
        guard point.y >= Self.rulerHeight else { return }
        if let note = composition.notes.reversed().first(where: { noteRect($0).contains(point) }) {
            selectedNote = note.id
            drag = NoteDrag(note: note, origin: point, resizing: point.x >= noteRect(note).maxX - 8)
        } else {
            let pitch = max(Self.lowestPitch, min(Self.highestPitch,
                Self.highestPitch - Int((point.y - Self.rulerHeight) / Self.rowHeight)))
            let maxStep = composition.bars * 4 * MIDIComposition.ticksPerBeat / snapTicks - 1
            let step = max(0, min(maxStep, Int(point.x / beatWidth *
                Double(MIDIComposition.ticksPerBeat) / Double(snapTicks))))
            let note = MIDINote(pitch: pitch, startTick: step * snapTicks,
                                durationTicks: min(MIDIComposition.ticksPerBeat,
                                                   composition.bars * 4 * MIDIComposition.ticksPerBeat - step * snapTicks))
            composition.notes.append(note)
            selectedNote = note.id
            drag = NoteDrag(note: note, origin: point, resizing: true)
        }
    }

    private func noteRect(_ note: MIDINote) -> CGRect {
        CGRect(x: Double(note.startTick) / Double(MIDIComposition.ticksPerBeat) * beatWidth,
               y: Self.rulerHeight + Double(Self.highestPitch - note.pitch) * Self.rowHeight,
               width: Double(note.durationTicks) / Double(MIDIComposition.ticksPerBeat) * beatWidth,
               height: Self.rowHeight)
    }

    private func noteName(_ pitch: Int) -> String {
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        return "\(names[pitch % 12])\(pitch / 12 - 1)"
    }

    private func deleteSelected() {
        guard let selectedNote else { return }
        composition.notes.removeAll { $0.id == selectedNote }
        self.selectedNote = nil
    }

    private func play() {
        do {
            errorMessage = nil
            try transport.play(composition)
        } catch { errorMessage = error.localizedDescription }
    }

    private func exportMIDI() {
        errorMessage = nil
        midiExport = MIDIExport(data: composition.midiData())
        exportingMIDI = true
    }

    private func exportWAV() {
        errorMessage = nil
        transport.stop()
        rendering = true
        let composition = composition
        Task {
            defer { rendering = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    let url = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
                    defer { try? FileManager.default.removeItem(at: url) }
                    try MIDITransport.renderWAV(composition, to: url)
                    return try Data(contentsOf: url)
                }.value
                wavExport = MasteredWav(data: data)
                exportingWAV = true
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

private struct NoteDrag {
    let note: MIDINote
    let origin: CGPoint
    let resizing: Bool
}

struct MIDIExport: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .midi) { $0.data }
    }
}
