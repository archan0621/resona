import SwiftUI

private struct ChordDraft: Identifiable {
    let id = UUID()
    let original: ChordBlock?
    let tick: Int
    let length: Int
    let text: String
}

struct ChordTrackView: View {
    @Binding var song: MIDIComposition
    let view: ArrangementViewport
    let step: Int
    let playhead: Int
    let suggested: MIDIChord?
    let selection: UUID?
    let dropTarget: Bool
    let select: (ChordBlock?) -> Void
    let analyze: () -> Void
    let createTrack: () -> Void
    let accompany: (Accompaniment) -> Void
    let export: ([ChordBlock]) -> Void
    @State private var draft: ChordDraft?
    @State private var dragging: ChordBlock?
    @State private var copying = false
    @State private var resizing = false
    @State private var candidate: ChordBlock?
    private let tint = Color(red: 0.69, green: 0.56, blue: 1)
    private var bar: Int { song.meter.barTicks }
    private var limit: Int { view.bars * bar }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "music.note.list").foregroundStyle(tint)
                Text("Chord").fontWeight(.semibold)
                Spacer()
                Button { add(at: playhead) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add Chord").help("Enter chords at the playhead")
                Menu {
                    Button("Analyze Current MIDI Track", action: analyze).disabled(song.current.drums || song.notes.isEmpty)
                    Menu("Add Chord Follower") {
                        ForEach(Accompaniment.allCases, id: \.self) { pattern in
                            Button(pattern.rawValue) { accompany(pattern) }
                        }
                    }.disabled(song.chords.isEmpty)
                    Button("Create MIDI Track from Chords", action: createTrack).disabled(song.chords.isEmpty)
                    Button("Export Chords as MIDI…") { export(song.chords) }.disabled(song.chords.isEmpty)
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Chord Track Options")
            }
            .controlSize(.small).padding(.horizontal, 10).frame(width: 185, height: 34)
            .background(Color(white: 0.18))
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    for i in view.visible {
                        context.fill(Path(CGRect(x: view.x(Double(i)), y: 0, width: 1, height: size.height)),
                                     with: .color(.white.opacity(0.15)))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { point in add(at: view.snappedTick(at: point.x, step: step)) }
                .onTapGesture { select(nil) }
                if song.chords.isEmpty {
                    Text("Double-click to enter chords or drag a MIDI region here")
                        .foregroundStyle(.secondary).padding(.leading, 10).allowsHitTesting(false)
                }
                ForEach(song.chords) { block in
                    if view.xForTick(block.endTick) > 0 && view.xForTick(block.startTick) < view.width {
                        cell(block)
                            .opacity(dragging?.id == block.id && !copying ? 0.28 : 1)
                            .gesture(gesture(block))
                            .onTapGesture(count: 2) { edit(block) }
                            .onTapGesture { select(block) }
                            .contextMenu {
                                Button("Edit Chord…") { edit(block) }
                                Button("Repeat Chord") {
                                    var next = block
                                    next.id = UUID()
                                    next.startTick = block.endTick
                                    if song.writeChords([next]) { select(next) }
                                }.disabled(block.endTick + block.durationTicks > 1024 * bar ||
                                    song.chords.contains { $0.startTick >= block.endTick && $0.startTick < block.endTick + block.durationTicks })
                                Button("Export Chord as MIDI…") { export([block]) }
                                Divider()
                                Button("Delete Chord", role: .destructive) {
                                    song.chords.removeAll { $0.id == block.id }
                                    select(nil)
                                }
                            }
                            .offset(x: max(0, view.xForTick(block.startTick)))
                    }
                }
                if let candidate {
                    cell(candidate, ghost: true)
                        .offset(x: max(0, view.xForTick(candidate.startTick))).allowsHitTesting(false)
                }
                Rectangle().fill(.white).frame(width: 1).offset(x: view.xForTick(playhead)).allowsHitTesting(false)
            }
            .frame(width: view.width, height: 34)
            .clipped()
            .background(tint.opacity(dropTarget ? 0.45 : 0.09))
            .overlay { if dropTarget { Rectangle().stroke(tint, lineWidth: 2).allowsHitTesting(false) } }
        }
        .frame(height: 34)
        .font(.caption)
        .overlay(alignment: .bottom) { Divider() }
        .sheet(item: $draft) { entry in
            ChordEntryView(draft: entry, existing: song.chords, meter: song.meter) { blocks in
                if song.writeChords(blocks, replacing: entry.original?.id) { select(blocks.first) }
                draft = nil
            }
        }
    }

    private func add(at tick: Int) {
        let chord = suggested ?? song.current.chord(at: tick)
        draft = ChordDraft(original: nil, tick: tick, length: bar, text: chord?.name ?? "C")
    }

    private func edit(_ block: ChordBlock) {
        draft = ChordDraft(original: block, tick: block.startTick, length: block.durationTicks, text: block.chord.name)
    }

    private func cell(_ block: ChordBlock, ghost: Bool = false) -> some View {
        let width = max(1, min(view.width, view.xForTick(block.endTick)) - max(0, view.xForTick(block.startTick)))
        let selected = selection == block.id
        let playing = block.ticks.contains(playhead)
        let color = ghost && !valid(block) ? Color.red : tint
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4).fill(color.opacity(ghost || selected ? 0.7 : playing ? 0.5 : 0.29))
            if width > 12 {
                Text(block.chord.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    .minimumScaleFactor(0.7).padding(.horizontal, 5)
            }
        }
        .overlay(alignment: .trailing) {
            if width > 22 && selected {
                Capsule().fill(.white.opacity(0.8)).frame(width: 2, height: 14).padding(.trailing, 4)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(selected ? .white : color.opacity(0.72)))
        .frame(width: max(1, width - 1), height: 26)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Chord " + block.chord.name)
        .accessibilityValue("Bar \(block.startTick / bar + 1) · \(block.durationTicks) ticks")
        .help("\(block.chord.name) · Double-click to edit · Drag to move · Drag right edge to resize · ⌥ drag to copy")
    }

    private func valid(_ block: ChordBlock) -> Bool {
        !song.chords.contains { $0.id != block.id && $0.ticks.overlaps(block.ticks) }
    }

    private func gesture(_ block: ChordBlock) -> some Gesture {
        DragGesture(minimumDistance: 3).onChanged { value in
            if dragging == nil {
                dragging = block
                let right = view.xForTick(block.endTick) - max(0, view.xForTick(block.startTick))
                resizing = value.startLocation.x > right - min(10, right / 3)
                copying = !resizing && NSEvent.modifierFlags.contains(.option)
            }
            var next = block
            let delta = view.tickDelta(value.translation.width, step: step)
            if resizing {
                next.durationTicks = min(limit - block.startTick, max(min(step, block.durationTicks), block.durationTicks + delta))
            } else {
                if copying { next.id = candidate?.id ?? UUID() }
                next.startTick = min(limit - block.durationTicks, max(0, block.startTick + delta))
            }
            candidate = next
        }.onEnded { _ in
            defer { dragging = nil; candidate = nil }
            guard let next = candidate, valid(next) else { return }
            if song.writeChords([next], replacing: copying ? nil : block.id) { select(next) }
        }
    }
}

private struct ChordEntryView: View {
    let draft: ChordDraft
    let existing: [ChordBlock]
    let meter: MIDIMeter
    let save: ([ChordBlock]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var length: Int
    @FocusState private var focused: Bool

    init(draft: ChordDraft, existing: [ChordBlock], meter: MIDIMeter, save: @escaping ([ChordBlock]) -> Void) {
        self.draft = draft
        self.existing = existing
        self.meter = meter
        self.save = save
        _text = State(initialValue: draft.text)
        _length = State(initialValue: draft.length)
    }

    private var progression: [ChordBlock]? {
        ChordBlock.progression(text, startingAt: draft.tick, length: length, meter: meter)
    }

    private var lengths: [Int] {
        let beat = meter.beatTicks
        let bar = meter.barTicks
        return Set([bar * 2, bar, bar / 2, beat * 2, beat, beat / 2, beat / 4, draft.length]).sorted(by: >)
    }

    private func lengthLabel(_ ticks: Int) -> String {
        if ticks == meter.barTicks { return "1 Bar" }
        if ticks == meter.barTicks * 2 { return "2 Bars" }
        if ticks == meter.beatTicks { return "1 Beat" }
        return String(format: "%g beats", Double(ticks) / Double(meter.beatTicks))
    }

    var body: some View {
        let blocks = progression
        let overlap = existing.contains { block in
            block.id != draft.original?.id && (blocks?.contains { $0.ticks.overlaps(block.ticks) } ?? false)
        }
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.original == nil ? "Add Chords" : "Edit Chord").font(.headline)
            TextField("Cmaj7  Am7  Dm7  G7", text: $text)
                .focused($focused).font(.title3).accessibilityLabel("Chord Symbols")
            HStack {
                Text("Bar \(draft.tick / meter.barTicks + 1) · Beat \(draft.tick % meter.barTicks / meter.beatTicks + 1)")
                Spacer()
                Picker("Each", selection: $length) {
                    ForEach(lengths, id: \.self) { ticks in
                        Text(lengthLabel(ticks)).tag(ticks)
                    }
                }.frame(width: 148)
            }
            if let blocks {
                Text(blocks.map(\.chord.name).joined(separator: "   →   ")).lineLimit(2).foregroundStyle(.cyan)
                if overlap { Text("Overlapping chord sections will be replaced.").foregroundStyle(.orange) }
            } else {
                Text("Check the chord names and project length. Try Cmaj7 Am7 Dm7 G7.").foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(overlap ? "Replace" : "Apply") { if let progression { save(progression) } }
                    .keyboardShortcut(.defaultAction).disabled(blocks == nil)
            }
        }
        .padding(22).frame(width: 428).onAppear { focused = true }
    }
}

struct PerformanceInspector: View {
    let map: PerformanceMap
    let selection: Range<Int>?
    let scope: String
    let change: (PerformanceMap) -> Void
    let editing: (Bool) -> Void
    let unlink: () -> Void

    private var style: PlayingStyle { map.style(at: selection?.lowerBound) }

    private func parameter<T>(_ key: WritableKeyPath<PlayingStyle, T>) -> Binding<T> {
        Binding(get: { style[keyPath: key] }, set: { value in
            var next = map
            next.edit(selection) { $0[keyPath: key] = value }
            change(next)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Following Chords", systemImage: "link").foregroundStyle(.purple).bold()
            Text(scope).monospacedDigit().foregroundStyle(.secondary)
            Picker("Pattern", selection: parameter(\.pattern)) {
                ForEach(Accompaniment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().accessibilityLabel("Accompaniment Pattern")
            LabeledContent("Intensity", value: String(style.intensity)).monospacedDigit()
            let intensity = parameter(\.intensity)
            Slider(value: Binding(get: { Double(intensity.wrappedValue) },
                                  set: { intensity.wrappedValue = Int($0.rounded()) }),
                   in: 0...100, step: 1, onEditingChanged: editing)
                .accessibilityLabel("Intensity").tint(.purple)
            Text("Complexity")
            Picker("Complexity", selection: parameter(\.complexity)) {
                ForEach(PlayingStyle.Complexity.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            if let selection {
                Button("Use Track Defaults") {
                    var next = map
                    next.set(nil, in: selection)
                    change(next)
                }.disabled(!map.sections.contains { $0.ticks.overlaps(selection) })
            } else {
                Text("Drag the ruler to edit a section.").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Editing notes or regions unlinks this track.").foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Unlink and Keep MIDI", action: unlink)
        }
        .controlSize(.small).font(.caption)
    }
}

struct TempoTrackView: View {
    @Binding var song: MIDIComposition
    let view: ArrangementViewport
    let step: Int
    let playhead: Int
    let editing: (Bool) -> Void

    private struct Drag {
        let original: MIDIComposition
        var preview: MIDIComposition
        let point: MIDITempoPoint
        let scale: ClosedRange<Int>
        let viewport: ArrangementViewport
        let copying: Bool
        let horizontal: Bool
        let fine: Bool
        var tick: Int
        var blocked = false
    }

    @State private var drag: Drag?
    @State private var editingTick: Int?
    @State private var entry = ""
    @State private var rejected = false
    private let tint = Color(red: 0.38, green: 0.79, blue: 1)
    private let height = 78.0
    private let inset = 10.0

    private var cursor: Int { min(max(0, playhead), song.endTick - 1) }

    private var points: [MIDITempoPoint] {
        let source = drag?.preview ?? song
        if source.tempoEvents.first?.tick == 0 { return source.tempoEvents }
        return [MIDITempoPoint(tick: 0, bpm: source.bpm)] + source.tempoEvents
    }

    private func scale(for points: [MIDITempoPoint]) -> ClosedRange<Int> {
        if let drag { return drag.scale }
        let low = points.reduce(song.bpm) { min($0, $1.bpm) }
        let high = points.reduce(song.bpm) { max($0, $1.bpm) }
        let bottom = max(4, low / 10 * 10 - 30)
        return bottom...min(999, (high + 9) / 10 * 10 + 30)
    }

    private func y(_ bpm: Int, in scale: ClosedRange<Int>) -> Double {
        let fraction = Double(scale.upperBound - bpm) / Double(scale.upperBound - scale.lowerBound)
        return min(height - inset, max(inset, inset + fraction * (height - 2 * inset)))
    }

    var body: some View {
        let events = points
        let range = scale(for: events)
        let current = drag?.tick ?? cursor
        let tempo = events.last { $0.tick <= current }?.bpm ?? song.bpm
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Tempo", systemImage: "metronome").fontWeight(.semibold)
                    Text("\(tempo) BPM").monospacedDigit().foregroundStyle(tint)
                }
                Spacer()
                Button { beginEntry(at: cursor) } label: { Image(systemName: "plus") }
                    .help("Set tempo at the playhead").accessibilityLabel("Set Tempo at Playhead")
                VStack(alignment: .trailing) {
                    Text("\(range.upperBound)")
                    Spacer()
                    Text("\(range.lowerBound)")
                }
                .monospacedDigit().foregroundStyle(.secondary).frame(width: 25).padding(.vertical, 4)
            }
            .controlSize(.small).padding(.horizontal, 10).frame(width: 185, height: height)
            .background(Color(white: 0.18))
            lane(events, scale: range)
        }
        .font(.caption)
        .frame(height: height)
        .overlay(alignment: .bottom) { Divider() }
        .onDisappear { finishDrag(commit: false) }
        .sheet(isPresented: Binding(get: { editingTick != nil }, set: { if !$0 { editingTick = nil } })) {
            if let tick = editingTick { editor(at: tick) }
        }
        .alert("Tempo change exceeds the project limit", isPresented: $rejected) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The audio would extend beyond 1024 bars.")
        }
    }

    private func lane(_ events: [MIDITempoPoint], scale: ClosedRange<Int>) -> some View {
        let visible = events.filter { (0...view.width).contains(view.xForTick($0.tick)) }
        return ZStack(alignment: .topLeading) {
            Canvas { context, size in
                var grid = Path()
                for i in view.visible {
                    let x = view.x(Double(i))
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: height))
                }
                for line in [inset, height / 2, height - inset] {
                    grid.move(to: CGPoint(x: 0, y: line))
                    grid.addLine(to: CGPoint(x: size.width, y: line))
                }
                context.stroke(grid, with: .color(.white.opacity(0.10)), lineWidth: 1)
                let first = events.last { view.xForTick($0.tick) <= 0 }?.bpm ?? song.bpm
                var level = y(first, in: scale)
                var curve = Path()
                curve.move(to: CGPoint(x: 0, y: level))
                for point in visible {
                    let x = view.xForTick(point.tick)
                    curve.addLine(to: CGPoint(x: x, y: level))
                    level = y(point.bpm, in: scale)
                    curve.addLine(to: CGPoint(x: x, y: level))
                }
                curve.addLine(to: CGPoint(x: size.width, y: level))
                context.stroke(curve, with: .color(tint), lineWidth: 1.5)
                for (i, point) in visible.enumerated() {
                    let x = view.xForTick(point.tick)
                    let next = i + 1 < visible.count ? view.xForTick(visible[i + 1].tick) : view.width
                    let level = y(point.bpm, in: scale)
                    if next - x > 35 {
                        let label = Text("\(point.bpm)").font(.caption2.monospacedDigit()).foregroundColor(tint)
                        context.draw(label, at: CGPoint(x: x + 8, y: level + (level < 20 ? 11 : -10)), anchor: .leading)
                    }
                }
            }
            ForEach(visible, id: \.tick) { point in
                handle(point, scale: scale)
            }
            Rectangle().fill(.white).frame(width: 1, height: height)
                .offset(x: view.xForTick(playhead)).allowsHitTesting(false)
        }
        .frame(width: view.width, height: height)
        .background(tint.opacity(0.065))
        .clipped()
        .contentShape(Rectangle())
        .gesture(laneGesture(visible, scale: scale))
        .help("Click to add a tempo point. Drag vertically for BPM or horizontally for time. Option-drag to copy.")
    }

    private func laneGesture(_ visible: [MIDITempoPoint], scale: ClosedRange<Int>) -> some Gesture {
        let taps = SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { action in
            switch action {
            case .first(let value): tap(value.location, double: true, points: visible, scale: scale)
            case .second(let value): tap(value.location, double: false, points: visible, scale: scale)
            }
        }
        let move = DragGesture(minimumDistance: 3).onChanged { value in
            if drag == nil, let point = hit(value.startLocation, in: visible, scale: scale) {
                let modifiers = NSEvent.modifierFlags
                let copy = modifiers.contains(.option)
                let horizontal = copy || abs(value.translation.width) > abs(value.translation.height)
                drag = Drag(original: song, preview: song, point: point, scale: scale, viewport: view, copying: copy,
                            horizontal: horizontal, fine: modifiers.contains(.shift), tick: point.tick)
                editing(true)
            }
            updateDrag(value.translation)
        }.onEnded { _ in finishDrag(commit: true) }
        return move.exclusively(before: taps)
    }

    private func tap(_ location: CGPoint, double: Bool, points: [MIDITempoPoint], scale: ClosedRange<Int>) {
        let tick = hit(location, in: points, scale: scale)?.tick ?? view.snappedTick(at: location.x, step: step)
        // A click near a handle may snap to its occupied tick. Keep the existing value intact.
        if tick == 0 || song.tempoEvents.contains(where: { $0.tick == tick }) {
            if double { beginEntry(at: tick) }
            return
        }
        let fraction = (location.y - inset) / (height - 2 * inset)
        let amount = Int((fraction * Double(scale.upperBound - scale.lowerBound)).rounded())
        apply(min(999, max(4, scale.upperBound - amount)), at: tick)
    }

    private func handle(_ point: MIDITempoPoint, scale: ClosedRange<Int>) -> some View {
        let active = point.tick == drag?.tick
        return Circle()
            .fill(active ? (drag?.blocked == true ? Color.red : .white) : tint)
            .overlay(Circle().stroke(Color(white: 0.12), lineWidth: 1))
            .frame(width: active ? 10 : 8, height: active ? 10 : 8)
            .frame(width: 18, height: 18).contentShape(Rectangle())
            .contextMenu {
                Button("Edit Tempo…") { beginEntry(at: point.tick) }
                Button("Delete Tempo Point") { apply(nil, at: point.tick) }.disabled(point.tick == 0)
            }
            .accessibilityLabel("Tempo at \(song.meter.position(point.tick))")
            .accessibilityValue("\(point.bpm) BPM")
            .accessibilityAction { beginEntry(at: point.tick) }
            .help("\(point.bpm) BPM · \(song.meter.position(point.tick)) · Double-click to edit · ⌥ drag to copy · ⇧ drag for fine BPM")
            .position(x: view.xForTick(point.tick), y: y(point.bpm, in: scale))
    }

    private func hit(_ location: CGPoint, in points: [MIDITempoPoint],
                     scale: ClosedRange<Int>) -> MIDITempoPoint? {
        func distance(_ point: MIDITempoPoint) -> Double {
            hypot(view.xForTick(point.tick) - location.x, y(point.bpm, in: scale) - location.y)
        }
        guard let point = points.min(by: { distance($0) < distance($1) }), distance(point) <= 10 else { return nil }
        return point
    }

    private func updateDrag(_ delta: CGSize) {
        guard var state = drag else { return }
        let original = state.point
        var tick = original.tick
        if state.horizontal, tick > 0 || state.copying {
            let x = state.viewport.xForTick(tick) + delta.width
            tick = state.viewport.snappedTick(at: x, step: step)
        }
        let units = state.fine ? 0.2 : Double(state.scale.upperBound - state.scale.lowerBound) / (height - 2 * inset)
        let bpm = state.horizontal ? original.bpm : min(999, max(4, original.bpm - Int((delta.height * units).rounded())))
        var preview = state.original
        state.blocked = state.copying
            ? !preview.copyTempoPoint(from: original.tick, to: tick)
            : !preview.moveTempo(from: original.tick, to: tick, bpm: bpm)
        state.tick = state.blocked ? original.tick : tick
        state.preview = preview
        drag = state
    }

    private func finishDrag(commit: Bool) {
        guard let state = drag else { return }
        // Only the mouse-up changes the playback timeline. Never overwrite a concurrent edit.
        if commit, !state.blocked, song == state.original, song != state.preview {
            song = state.preview
        }
        drag = nil
        editing(false)
    }

    private func beginEntry(at tick: Int) {
        entry = String(song.tempoMap.bpm(at: tick))
        editingTick = tick
    }

    private func editor(at tick: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Tempo at \(song.meter.position(tick))").font(.headline)
            HStack {
                TextField("Tempo", text: $entry).frame(width: 80).monospacedDigit()
                Text("BPM  (4–999)").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { editingTick = nil }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard let value = Int(entry) else { return }
                    editingTick = nil
                    apply(value, at: tick)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!(4...999).contains(Int(entry) ?? 0))
            }
        }
        .padding(20).frame(width: 270)
    }

    private func apply(_ value: Int?, at tick: Int) {
        var next = song
        guard next.setTempo(value, at: tick) else { rejected = true; return }
        editing(true)
        song = next
        editing(false)
    }
}
