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
    let operations: () -> Void

    private struct CurveHandle {
        let point: MIDITempoPoint
        let center: CGPoint
        let rise: Double
        let width: Double
        let fraction: Double

        func curve(after delta: CGSize, fine: Bool) -> MIDITempoCurve {
            let horizontal = -Double(delta.width) / max(20, width * 0.25)
            let sensitivity = max(12, abs(rise) * fraction * (1 - fraction))
            let vertical = Double(delta.height) / (rise > 0 ? sensitivity : -sensitivity)
            let amount = abs(delta.width) > abs(delta.height) ? horizontal : vertical
            let initial = point.curve ?? MIDITempoCurve()
            let bend = initial.bend + amount * (fine ? 0.2 : 1)
            return MIDITempoCurve(bend: min(1, max(-1, bend)), division: initial.division)
        }
    }

    private struct Transition {
        let point: MIDITempoPoint
        let start: CGPoint
        let end: CGPoint
        var width: Double { end.x - start.x }
        var rise: Double { end.y - start.y }

        func position(_ u: Double, on curve: MIDITempoCurve) -> CGPoint {
            CGPoint(x: start.x + width * u, y: start.y + rise * curve.fraction(u))
        }

        func contains(_ location: CGPoint) -> Bool {
            guard let curve = point.curve, location.x > start.x, location.x < end.x else { return false }
            let u = (location.x - start.x) / width
            return abs(location.y - position(u, on: curve).y) <= 5
        }

        func append(to path: inout Path, visibleWidth: Double) {
            guard let curve = point.curve else {
                path.move(to: CGPoint(x: max(0, start.x), y: start.y))
                path.addLine(to: CGPoint(x: min(visibleWidth, end.x), y: start.y))
                if end.x <= visibleWidth { path.addLine(to: end) }
                return
            }
            // Restrict the quadratic to its visible interval, retaining both endpoints'
            // influence even when the entire viewport lies inside a single ramp.
            let left = max(0, -start.x / width)
            let right = min(1, (visibleWidth - start.x) / width)
            let a = position(left, on: curve)
            let b = position(right, on: curve)
            let mid = position((left + right) / 2, on: curve)
            let control = CGPoint(x: mid.x, y: 2 * mid.y - (a.y + b.y) / 2)
            path.move(to: a)
            path.addQuadCurve(to: b, control: control)
        }

        func handle(visibleWidth: Double) -> CurveHandle? {
            guard rise != 0 else { return nil }
            let center: CGPoint
            let fraction: Double
            if let curve = point.curve {
                let left = max(9, Double(start.x) + 16)
                let right = min(visibleWidth - 9, Double(end.x) - 16)
                guard left <= right else { return nil }
                let x = min(right, max(left, Double(start.x) + width / 2))
                fraction = (x - start.x) / width
                center = position(fraction, on: curve)
            } else {
                // Pull the corner handle away from a nearby tempo point so both remain usable.
                guard end.x <= visibleWidth else { return nil }
                let x = min(visibleWidth - 8, Double(end.x) - (abs(rise) < 17 ? 17 : 0))
                guard x >= max(8, start.x + 16) else { return nil }
                center = CGPoint(x: x, y: start.y)
                fraction = 0.5
            }
            return CurveHandle(point: point, center: center, rise: rise, width: width, fraction: fraction)
        }
    }

    private struct Drag {
        let original: MIDIComposition
        var preview: MIDIComposition
        let point: MIDITempoPoint
        let scale: ClosedRange<Int>
        let viewport: ArrangementViewport
        let copying: Bool
        let horizontal: Bool
        let fine: Bool
        let curve: CurveHandle?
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

    private struct DrawingKey: Equatable {
        let viewport: ArrangementViewport
        let bpm: Int
        let events: [MIDITempoPoint]
        let focus: Int?
        let lockedScale: ClosedRange<Int>?
    }

    private struct Drawing {
        let scale: ClosedRange<Int>
        var trace = Path()
        var handles = [MIDITempoPoint]()
        var labels = [MIDITempoPoint]()
        var nodes = [CurveHandle]()
        var ramps = [Transition]()
    }

    // The playhead and its BPM change every frame. Reuse the stationary geometry.
    private final class DrawingCache {
        var last: (key: DrawingKey, drawing: Drawing)?
    }
    @State private var cache = DrawingCache()

    private func drawing(for source: MIDIComposition) -> Drawing {
        let key = DrawingKey(viewport: view, bpm: source.bpm, events: source.tempoEvents,
                             focus: drag?.tick, lockedScale: drag?.scale)
        if let last = cache.last, last.key == key { return last.drawing }
        let scale: ClosedRange<Int>
        if let last = cache.last, last.key.bpm == key.bpm, last.key.events == key.events,
           last.key.lockedScale == key.lockedScale {
            scale = last.drawing.scale
        } else {
            scale = self.scale(for: source.tempoEvents)
        }
        var result = Drawing(scale: scale)
        let events = source.tempoEvents
        // Include exactly one predecessor so a ramp or held value can enter from the left.
        var low = 0
        var high = events.count
        while low < high {
            let mid = (low + high) / 2
            if view.xForTick(events[mid].tick) < 0 { low = mid + 1 } else { high = mid }
        }
        var index = max(0, low - 1)
        var previous = MIDITempoPoint(tick: 0, bpm: source.bpm)
        if index < events.count, low > 0 || events[index].tick == 0 {
            previous = events[index]
            index += 1
        }
        var left = view.xForTick(previous.tick)
        var lastHandle = -Double.infinity
        let focusX = key.focus.map { view.xForTick($0) }.flatMap { (0...view.width).contains($0) ? $0 : nil }
        while left <= view.width {
            let next = index < events.count ? events[index] : nil
            let right = next.map { view.xForTick($0.tick) } ?? view.width
            // Thin the controls only. Every tempo transition remains in the trace.
            if left >= 0 {
                let nearFocus = focusX.map { abs(left - $0) < 18 } ?? false
                if previous.tick == key.focus || (!nearFocus && left - lastHandle >= 18) {
                    result.handles.append(previous)
                    lastHandle = left
                }
                if min(view.width, right) - left > 60 { result.labels.append(previous) }
            }
            let start = CGPoint(x: left, y: y(previous.exactBPM, in: scale))
            guard let next else {
                result.trace.move(to: CGPoint(x: max(0, left), y: start.y))
                result.trace.addLine(to: CGPoint(x: view.width, y: start.y))
                break
            }
            let end = CGPoint(x: right, y: y(next.exactBPM, in: scale))
            let segment = Transition(point: next, start: start, end: end)
            segment.append(to: &result.trace, visibleWidth: view.width)
            if next.curve != nil { result.ramps.append(segment) }
            if let node = segment.handle(visibleWidth: view.width) { result.nodes.append(node) }
            previous = next
            left = right
            index += 1
        }
        cache.last = (key, result)
        return result
    }

    private func scale(for points: [MIDITempoPoint]) -> ClosedRange<Int> {
        if let drag { return drag.scale }
        let low = points.reduce(song.bpm) { min($0, $1.bpm) }
        let high = points.reduce(song.bpm) { max($0, $1.bpm) }
        let bottom = max(4, low / 10 * 10 - 30)
        return bottom...min(999, (high + 9) / 10 * 10 + 30)
    }

    private func y(_ bpm: Double, in scale: ClosedRange<Int>) -> Double {
        let fraction = (Double(scale.upperBound) - bpm) / Double(scale.upperBound - scale.lowerBound)
        return min(height - inset, max(inset, inset + fraction * (height - 2 * inset)))
    }

    var body: some View {
        let source = drag?.preview ?? song
        let chart = drawing(for: source)
        let range = chart.scale
        let current = drag?.curve == nil ? (drag?.tick ?? cursor) : cursor
        let tempo = source.tempoMap.bpm(at: current)
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                VStack(alignment: .leading, spacing: 6) {
                    Button(action: operations) {
                        HStack(spacing: 4) {
                            Image(systemName: "metronome").foregroundStyle(tint)
                            Text("Tempo").fontWeight(.semibold)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Tempo Operations…")
                    .accessibilityLabel("Tempo Operations…")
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
            lane(chart)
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

    private func lane(_ chart: Drawing) -> some View {
        let scale = chart.scale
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
                context.stroke(chart.trace, with: .color(tint), lineWidth: 1.5)
                for point in chart.labels {
                    let x = view.xForTick(point.tick)
                    let level = y(point.exactBPM, in: scale)
                    let label = Text("\(point.bpm)").font(.caption2.monospacedDigit()).foregroundColor(tint)
                    context.draw(label, at: CGPoint(x: x + 8, y: level + (level < 20 ? 11 : -10)), anchor: .leading)
                }
            }
            .allowsHitTesting(false)
            ForEach(chart.nodes, id: \.point.tick) { node in curveHandle(node) }
            ForEach(chart.handles, id: \.tick) { point in
                handle(point, scale: scale)
            }
            Rectangle().fill(.white).frame(width: 1, height: height)
                .offset(x: view.xForTick(playhead)).allowsHitTesting(false)
        }
        .frame(width: view.width, height: height)
        .background(tint.opacity(0.065))
        .clipped()
        .contentShape(Rectangle())
        .gesture(laneGesture(chart.handles, nodes: chart.nodes, segments: chart.ramps, scale: scale))
        .help("Click to add a tempo point. Drag vertically for BPM or horizontally for time. Option-drag to copy.")
    }

    private func laneGesture(_ visible: [MIDITempoPoint], nodes: [CurveHandle],
                             segments: [Transition], scale: ClosedRange<Int>) -> some Gesture {
        func node(at position: CGPoint) -> CurveHandle? {
            nodes.first { hypot($0.center.x - position.x, $0.center.y - position.y) <= 7 }
        }
        func select(_ location: CGPoint, double: Bool) {
            if let handle = node(at: location) {
                if double, handle.point.curve != nil { applyCurve(nil, at: handle.point.tick) }
                return
            }
            let onCurve = segments.contains { $0.contains(location) }
            tap(location, double: double, points: visible, scale: scale, onCurve: onCurve)
        }
        let taps = SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { action in
            switch action {
            case .first(let value): select(value.location, double: true)
            case .second(let value): select(value.location, double: false)
            }
        }
        let move = DragGesture(minimumDistance: 3).onChanged { value in
            if drag == nil {
                let curve = node(at: value.startLocation)
                guard let point = curve?.point ?? hit(value.startLocation, in: visible, scale: scale) else { return }
                let modifiers = NSEvent.modifierFlags
                let copy = modifiers.contains(.option)
                let horizontal = copy || abs(value.translation.width) > abs(value.translation.height)
                drag = Drag(original: song, preview: song, point: point, scale: scale, viewport: view, copying: copy,
                            horizontal: horizontal, fine: modifiers.contains(.shift), curve: curve, tick: point.tick)
                editing(true)
            }
            updateDrag(value.translation)
        }.onEnded { _ in finishDrag(commit: true) }
        return move.exclusively(before: taps)
    }

    private func tap(_ location: CGPoint, double: Bool, points: [MIDITempoPoint],
                     scale: ClosedRange<Int>, onCurve: Bool) {
        let tick = hit(location, in: points, scale: scale)?.tick ?? view.snappedTick(at: location.x, step: step)
        // A click near a handle may snap to its occupied tick. Keep the existing value intact.
        if tick == 0 || song.tempoEvents.contains(where: { $0.tick == tick }) {
            if double { beginEntry(at: tick) }
            return
        }
        if onCurve {
            commit { $0.insertTempoPoint(at: tick) }
            return
        }
        let fraction = (location.y - inset) / (height - 2 * inset)
        let amount = Int((fraction * Double(scale.upperBound - scale.lowerBound)).rounded())
        apply(min(999, max(4, scale.upperBound - amount)), at: tick)
    }

    private func handle(_ point: MIDITempoPoint, scale: ClosedRange<Int>) -> some View {
        let active = point.tick == drag?.tick && drag?.curve == nil
        return Circle()
            .fill(active ? (drag?.blocked == true ? Color.red : .white) : tint)
            .overlay(Circle().stroke(Color(white: 0.12), lineWidth: 1))
            .frame(width: active ? 10 : 8, height: active ? 10 : 8)
            .frame(width: 18, height: 18).contentShape(Rectangle())
            .contextMenu {
                Button("Edit Tempo…") { beginEntry(at: point.tick) }
                if point.tick > 0 { curveMenu(point) }
                Button("Delete Tempo Point") { apply(nil, at: point.tick) }.disabled(point.tick == 0)
            }
            .accessibilityLabel("Tempo at \(song.meter.position(point.tick))")
            .accessibilityValue("\(point.bpm) BPM")
            .accessibilityAction { beginEntry(at: point.tick) }
            .help("\(point.bpm) BPM · \(song.meter.position(point.tick)) · Double-click to edit · ⌥ drag to copy · ⇧ drag for fine BPM")
            .position(x: view.xForTick(point.tick), y: y(point.exactBPM, in: scale))
    }

    private func curveHandle(_ node: CurveHandle) -> some View {
        let active = node.point.tick == drag?.curve?.point.tick
        let isStep = node.point.curve == nil
        let color = active ? (drag?.blocked == true ? Color.red : .white) : tint
        return RoundedRectangle(cornerRadius: 1)
            .fill(isStep ? Color(white: 0.16) : color)
            .overlay(RoundedRectangle(cornerRadius: 1).stroke(color, lineWidth: 1.5))
            .frame(width: 6, height: 6)
            .rotationEffect(.degrees(isStep ? 0 : 45))
            .frame(width: 14, height: 14).contentShape(Rectangle())
            .contextMenu { curveMenu(node.point) }
            .accessibilityLabel("Tempo curve ending at \(song.meter.position(node.point.tick))")
            .accessibilityValue(isStep ? "Step" : "Snap 1/\(node.point.curve?.division ?? 64)")
            .help(isStep ? "Drag to create a tempo curve" : "Drag to shape · Double-click to remove · Right-click for curve snap")
            .position(node.center)
    }

    @ViewBuilder
    private func curveMenu(_ point: MIDITempoPoint) -> some View {
        Menu("Tempo Curve") {
            curveOption("Step", bend: nil, point: point)
            curveOption("Linear", bend: 0, point: point)
            curveOption("Early", bend: 1, point: point)
            curveOption("Late", bend: -1, point: point)
        }
        Menu("Curve Snap") {
            ForEach(MIDITempoCurve.divisions, id: \.self) { division in
                Button {
                    let curve = MIDITempoCurve(bend: point.curve?.bend ?? 0, division: division)
                    applyCurve(curve, at: point.tick)
                } label: {
                    if point.curve?.division == division { Label("1/\(division)", systemImage: "checkmark") }
                    else { Text("1/\(division)") }
                }
            }
        }
        .disabled(point.curve == nil)
    }

    private func curveOption(_ title: String, bend: Double?, point: MIDITempoPoint) -> some View {
        Button {
            let curve = bend.map { MIDITempoCurve(bend: $0, division: point.curve?.division ?? 64) }
            applyCurve(curve, at: point.tick)
        } label: {
            if point.curve?.bend == bend { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }

    private func applyCurve(_ curve: MIDITempoCurve?, at tick: Int) {
        commit { $0.setTempoCurve(curve, at: tick) }
    }

    private func hit(_ location: CGPoint, in points: [MIDITempoPoint],
                     scale: ClosedRange<Int>) -> MIDITempoPoint? {
        func distance(_ point: MIDITempoPoint) -> Double {
            hypot(view.xForTick(point.tick) - location.x, y(point.exactBPM, in: scale) - location.y)
        }
        guard let point = points.min(by: { distance($0) < distance($1) }), distance(point) <= 10 else { return nil }
        return point
    }

    private func updateDrag(_ delta: CGSize) {
        guard var state = drag else { return }
        let original = state.point
        if let node = state.curve {
            var preview = state.original
            state.blocked = !preview.setTempoCurve(node.curve(after: delta, fine: state.fine), at: original.tick)
            state.preview = preview
            drag = state
            return
        }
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
        commit { $0.setTempo(value, at: tick) }
    }

    private func commit(_ change: (inout MIDIComposition) -> Bool) {
        var next = song
        guard change(&next) else { rejected = true; return }
        guard next != song else { return }
        editing(true)
        song = next
        editing(false)
    }
}
