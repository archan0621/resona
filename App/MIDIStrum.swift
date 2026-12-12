import SwiftUI

struct MIDIStrumSettings: Equatable {
    enum Direction: String, CaseIterable {
        case up = "Low to High", down = "High to Low", alternate = "Alternate"
    }

    var direction = Direction.up
    var spread = 60
    var velocity = 0
    var preserveEnds = true

    func strummed(_ song: MIDIComposition, ids: Set<UUID>) -> MIDIComposition {
        var result = song
        for index in song.tracks.indices where !song.tracks[index].drums {
            let track = song.tracks[index]
            var notes = track.notes
            let selected = notes.indices.filter { ids.contains(notes[$0].id) }
            guard selected.count >= 2 else { continue }
            let groups = Dictionary(grouping: selected) { notes[$0].startTick }
            let attacks = groups.keys.sorted().filter { tick in
                Set((groups[tick] ?? []).map { notes[$0].pitch }).count > 1
            }
            let regions = track.regions
            var region = 0
            // Limit each gate to its next same-key attack, including unselected notes.
            var next = [Int: Int]()
            var limits = [Int: Int]()
            for i in notes.indices.sorted(by: { notes[$0].startTick > notes[$1].startTick }) {
                let note = notes[i]
                limits[i] = next[note.pitch]
                next[note.pitch] = note.startTick
            }
            for (number, tick) in attacks.enumerated() {
                while region < regions.count && tick >= regions[region].endTick { region += 1 }
                guard region < regions.count, regions[region].ticks.contains(tick),
                      let group = groups[tick] else { continue }
                let descending = direction == .down || (direction == .alternate && !number.isMultiple(of: 2))
                let voices = Dictionary(grouping: group) { notes[$0].pitch }
                let pitches = voices.keys.sorted { descending ? $0 > $1 : $0 < $1 }
                let last = pitches.count - 1
                let end = regions[region].sourceEnd
                let nextChord = number + 1 < attacks.count ? attacks[number + 1] : end
                let span = max(0, min(spread, end - tick - 1, nextChord - tick - 1))
                for (rank, pitch) in pitches.enumerated() {
                    let delay = (span * rank + last / 2) / last
                    let accent = Int((Double(velocity * rank) / Double(last)).rounded())
                    for i in voices[pitch] ?? [] {
                        let original = notes[i]
                        let ceiling = min(end, limits[i] ?? end)
                        guard tick < ceiling else { continue }
                        let shift = min(delay, ceiling - tick - 1, preserveEnds ? original.durationTicks - 1 : delay)
                        if shift > 0 {
                            notes[i].startTick += shift
                            let length = original.durationTicks - (preserveEnds ? shift : 0)
                            notes[i].durationTicks = min(length, ceiling - notes[i].startTick)
                        }
                        notes[i].velocity = min(127, max(1, original.velocity + accent))
                    }
                }
            }
            if notes != track.notes { result.tracks[index].notes = notes }
        }
        return result
    }
}

struct MIDIStrumView: View {
    let song: MIDIComposition
    let ids: Set<UUID>
    let apply: (MIDIComposition) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var settings = MIDIStrumSettings()
    @StateObject private var transport = MIDITransport()
    @State private var error: String?

    var body: some View {
        let edited = settings.strummed(song, ids: ids)
        let changed = edited != song
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Strum Chords", systemImage: "guitars").font(.title2.bold())
                Spacer()
                Button("Reset") { settings = MIDIStrumSettings() }
            }
            Picker("Direction", selection: $settings.direction) {
                ForEach(MIDIStrumSettings.Direction.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            preview(edited)
            adjustment("Spread", value: $settings.spread, range: 0...240, suffix: " ticks")
            adjustment("Velocity Change", value: $settings.velocity, range: -126...126, suffix: "")
            Toggle("Keep original note ends", isOn: $settings.preserveEnds)
            Text("Spread and velocity change run from the first to the last note. Chords start together on one instrument track.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red) }
            Divider()
            HStack {
                Button("Original") { listen(song) }
                Button("Preview") { listen(edited) }.disabled(!changed)
                Button { transport.stop() } label: { Image(systemName: "stop.fill") }
                    .accessibilityLabel("Stop Preview").disabled(!transport.isPlaying)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply(edited); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(!changed)
            }
        }
        .padding(20).frame(width: 490)
        .onChange(of: settings) { _, _ in transport.stop() }
        .onDisappear { transport.stop() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                if transport.isPlaying { transport.update() }
            }
        }
    }

    private func adjustment(_ label: String, value: Binding<Int>, range: ClosedRange<Double>, suffix: String) -> some View {
        HStack {
            Text(label).frame(width: 110, alignment: .leading)
            Slider(value: Binding(get: { Double(value.wrappedValue) },
                                  set: { value.wrappedValue = Int($0.rounded()) }), in: range, step: 1)
                .accessibilityLabel(label)
            Text("\(value.wrappedValue)\(suffix)").monospacedDigit().frame(width: 66, alignment: .trailing)
        }
    }

    private func listen(_ source: MIDIComposition) {
        transport.stop()
        error = nil
        guard var clip = RollNotes(source, ids: ids)?.excerpt(in: source) else { return }
        clip.outputVolume = source.outputVolume
        clip.outputEQ = source.outputEQ
        for i in clip.tracks.indices {
            clip.tracks[i].muted = false
            clip.tracks[i].solo = false
        }
        do { try transport.play(clip) }
        catch { self.error = error.localizedDescription }
    }

    private func preview(_ edited: MIDIComposition) -> some View {
        let original = song.tracks.flatMap(\.notes).filter { ids.contains($0.id) }
        let result = edited.tracks.flatMap(\.notes).filter { ids.contains($0.id) }
        let pairs = Array(zip(original, result))
        let changed = pairs.filter { $0.0 != $0.1 }
        let attacks = Set(changed.map { $0.0.startTick })
        let visible = pairs.filter { attacks.contains($0.0.startTick) }
        let start = attacks.min() ?? 0
        let stop = visible.map { $0.1.startTick + $0.1.durationTicks }.max() ?? 1
        let pitches = Set(visible.map { $0.0.pitch }).sorted(by: >)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Original").foregroundStyle(.secondary)
                Text("Strummed").foregroundStyle(.cyan)
                Spacer()
                Text("\(changed.count) notes changed").monospacedDigit()
            }.font(.caption)
            Canvas { context, size in
                let scale = size.width / Double(max(stop - start, 1))
                let row = size.height / Double(max(pitches.count, 1))
                for (before, after) in visible {
                    guard let index = pitches.firstIndex(of: before.pitch) else { continue }
                    for (position, note) in [before, after].enumerated() {
                        let isOriginal = position == 0
                        let rect = CGRect(x: Double(note.startTick - start) * scale,
                                          y: (Double(index) + (isOriginal ? 0.1 : 0.5)) * row,
                                          width: max(1, Double(note.durationTicks) * scale),
                                          height: min(9, row * 0.38))
                        let color = isOriginal ? Color.gray : Color.cyan.opacity(0.45 + Double(note.velocity) / 240)
                        context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color))
                    }
                }
            }
            .padding(9).frame(height: 112).background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if changed.isEmpty {
                    Text("No change. Select simultaneous notes and increase the spread.")
                        .foregroundStyle(.secondary).font(.callout)
                }
            }
        }
    }
}
