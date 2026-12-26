import SwiftUI

private struct ChordDraft: Identifiable {
    let id = UUID()
    let original: ChordBlock?
    let tick: Int
    let length: Int
    let text: String
}

struct ChordTrackView: View {
    @Environment(\.trackHeaderWidth) private var headerWidth
    @Binding var song: MIDIComposition
    let view: ArrangementViewport
    let snap: ArrangementSnap
    let division: Int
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
    private var limit: Int { song.endTick }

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
            .controlSize(.small).padding(.horizontal, 10).frame(width: headerWidth, height: 34)
            .background(Color(white: 0.18))
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    for i in view.visible {
                        context.fill(Path(CGRect(x: view.xForTick(song.meter.tick(atBar: i)), y: 0, width: 1, height: size.height)),
                                     with: .color(.white.opacity(0.15)))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { point in add(at: view.snappedTick(at: point.x, snap: snap, division: division)) }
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
                                }.disabled(block.endTick + block.durationTicks > song.meter.tick(atBar: 1024) ||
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
        let length = song.meter.tick(tick, advancingBars: 1) - tick
        draft = ChordDraft(original: nil, tick: tick, length: length, text: chord?.name ?? "C")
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
        .accessibilityValue("Position \(song.meter.position(block.startTick)) · \(block.durationTicks) ticks")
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
            let anchor = resizing ? block.endTick : block.startTick
            let delta = view.tickDelta(value.translation.width, from: anchor, snap: snap, division: division)
            if resizing {
                let step = view.step(at: block.startTick, snap: snap, division: division)
                let minimum = view.meter.trimMinimum(in: block.ticks, leading: false, step: step)
                next.durationTicks = min(limit - block.startTick, max(minimum, block.durationTicks + delta))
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

    private var beat: Int { meter.at(draft.tick).beatTicks }
    private var bar: Int { meter.tick(draft.tick, advancingBars: 1) - draft.tick }
    private var twoBars: Int { meter.tick(draft.tick, advancingBars: 2) - draft.tick }

    private var progression: [ChordBlock]? {
        ChordBlock.progression(text, startingAt: draft.tick, length: length, meter: meter,
                               barsPerChord: length == bar ? 1 : (length == twoBars ? 2 : nil))
    }

    private var lengths: [Int] {
        Set([twoBars, bar, max(1, bar / 2), beat * 2, beat, beat / 2, beat / 4, draft.length]).sorted(by: >)
    }

    private func lengthLabel(_ ticks: Int) -> String {
        if ticks == bar { return "1 Bar" }
        if ticks == twoBars { return "2 Bars" }
        if ticks == beat { return "1 Beat" }
        return String(format: "%g beats", Double(ticks) / Double(beat))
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
                Text("Position \(meter.position(draft.tick))")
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
