import SwiftUI

enum MIDIVoicing: String, CaseIterable {
    case up = "Invert Up", down = "Invert Down", open = "Open", close = "Close", drop2 = "Drop 2", smooth = "Smooth"

    var detail: String {
        switch self {
        case .up: "Move the lowest note above the highest."
        case .down: "Move the highest note below the lowest."
        case .open: "Spread a close chord by raising alternate voices one octave."
        case .close: "Bring the upper voices into the octave above the bass."
        case .drop2: "Lower the second highest voice of a close chord by one octave."
        case .smooth: "Keep the first chord on each track and choose nearby inversions for the following chords."
        }
    }

    struct Change: Identifiable {
        let id: UUID
        let tick: Int
        let instrument: String
        let before: [Int]
        let after: [Int]
    }

    struct Result {
        var song: MIDIComposition
        var chords = [Change]()
        var blocked = 0
    }

    func preview(_ song: MIDIComposition, ids: Set<UUID>) -> Result {
        var result = Result(song: song)
        for (index, part) in song.tracks.enumerated() where !part.drums {
            let notes = part.notes
            guard notes.contains(where: { ids.contains($0.id) }) else { continue }
            let title = part.title
            let events = Dictionary(grouping: notes.indices, by: { notes[$0].startTick })
            let attacks = events.keys.sorted()
            var output = notes
            var future = [Int: [Int]]()
            for tick in attacks.reversed() {
                for i in events[tick] ?? [] { future[notes[i].pitch, default: []].append(tick) }
            }
            var held = [Int: Int]()
            var previous = [Int]()
            let blocks = part.regions
            var block = 0
            for tick in attacks {
                guard let atTick = events[tick] else { continue }
                let group = atTick.filter { ids.contains(notes[$0].id) }.sorted { notes[$0].pitch < notes[$1].pitch }
                for i in atTick {
                    let note = notes[i]
                    _ = future[note.pitch]?.popLast()
                    if !ids.contains(note.id) { held[note.pitch] = max(held[note.pitch] ?? 0, tick + note.durationTicks) }
                }
                defer {
                    for i in group {
                        let note = output[i]
                        held[note.pitch] = max(held[note.pitch] ?? 0, tick + note.durationTicks)
                    }
                }
                guard group.count >= 2 else { continue }
                while block < blocks.count && blocks[block].endTick <= tick { block += 1 }
                guard block < blocks.count, (blocks[block].startTick..<blocks[block].sourceEnd).contains(tick) else { continue }
                let pitches = group.map { notes[$0].pitch }
                guard Set(pitches).count == pitches.count else { continue }
                let candidate = proposals(pitches, previous: previous).first { proposed in
                    guard Set(proposed).count == proposed.count else { return false }
                    for (i, pitch) in zip(group, proposed) where pitch != notes[i].pitch {
                        guard (0...127).contains(pitch), (held[pitch] ?? 0) <= tick,
                              tick + notes[i].durationTicks <= (future[pitch]?.last ?? Int.max) else { return false }
                    }
                    return true
                }
                if let candidate {
                    for (i, pitch) in zip(group, candidate) { output[i].pitch = pitch }
                } else {
                    result.blocked += 1
                }
                previous = (candidate ?? pitches).sorted()
                result.chords.append(Change(id: notes[group[0]].id, tick: tick, instrument: title,
                                             before: pitches, after: previous))
            }
            if output != notes { result.song.tracks[index].notes = output }
        }
        result.chords.sort { $0.tick < $1.tick }
        return result
    }

    // Keep pitches in original note order until assignment so each voice keeps its own gate and velocity.
    private func proposals(_ pitches: [Int], previous: [Int]) -> [[Int]] {
        let bass = pitches[0]
        let top = pitches.count - 1
        let shift = ((pitches[top] - bass) / 12 + 1) * 12
        var result = pitches
        if self == .up { result[0] += shift; return [result] }
        if self == .down { result[top] -= shift; return [result] }
        if self == .smooth && previous.isEmpty { return [pitches] }

        // Pack duplicates in successive octaves so octave doublings remain distinct.
        var taken = Set<Int>()
        for i in pitches.indices {
            var key = bass + (pitches[i] - bass) % 12
            while taken.contains(key) { key += 12 }
            taken.insert(key)
            result[i] = key
        }
        let order = pitches.indices.sorted { result[$0] < result[$1] }
        switch self {
        case .open:
            for rank in stride(from: 1, through: top, by: 2) { result[order[rank]] += 12 }
        case .drop2:
            guard pitches.count >= 3 else { return [pitches] }
            result[order[top - 1]] -= 12
        case .smooth:
            // Compare voices by register, including progressions that add or remove a voice.
            func motion(_ chord: [Int]) -> Int {
                let voices = chord.sorted()
                return voices.indices.reduce(0) { sum, rank in
                    let target = (rank * (previous.count - 1) + top / 2) / top
                    return sum + abs(voices[rank] - previous[target])
                }
            }
            let baseline = motion(pitches)
            guard baseline > 0 else { return [pitches] }
            var candidates = [(pitches: [Int], travel: Int, moved: Int)]()
            for i in order {
                for octave in -10...10 {
                    let shape = result.map { $0 + octave * 12 }
                    guard shape.allSatisfy({ (0...127).contains($0) }) else { continue }
                    let travel = motion(shape)
                    guard travel < baseline else { continue }
                    let moved = zip(shape, pitches).reduce(0) { $0 + abs($1.0 - $1.1) }
                    candidates.append((shape, travel, moved))
                }
                result[i] += 12
            }
            candidates.sort { ($0.travel, $0.moved) < ($1.travel, $1.moved) }
            return candidates.map { $0.pitches } + [pitches]
        default: break
        }
        return [result]
    }
}

struct MIDIVoicingView: View {
    let song: MIDIComposition
    let ids: Set<UUID>
    let apply: (MIDIComposition) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var transport = MIDITransport()
    @State private var mode = MIDIVoicing.up

    var body: some View {
        let result = mode.preview(song, ids: ids)
        let changed = result.chords.filter { $0.before != $0.after }.count
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("Chord Voicing", systemImage: "pianokeys").font(.title2.bold())
                Spacer()
                Text("\(changed) of \(result.chords.count) changed").foregroundStyle(.secondary)
            }
            Picker("Voicing", selection: $mode) {
                ForEach(MIDIVoicing.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
            }
            .pickerStyle(.segmented).labelsHidden()
            Text(mode.detail).font(.callout)
            HStack {
                Text("Track · Beat").frame(width: 110, alignment: .leading)
                Text("Original").frame(width: 205)
                Spacer()
                Text("Preview").frame(width: 205).foregroundStyle(.cyan)
            }
            .font(.caption.bold())
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(result.chords) { change in
                        row(change)
                        Divider()
                    }
                }.padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity).frame(height: 202)
            .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if result.chords.isEmpty {
                    Text("Select notes that start together on the same instrument track.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if result.blocked > 0 {
                Text("\(result.blocked) skipped to avoid overlapping notes or out-of-range pitches.")
                    .font(.caption).foregroundStyle(.orange)
            }
            MIDITransformAudition(original: song, preview: result.song, ids: ids, transport: transport)
            HStack {
                Spacer()
                Button("Cancel") { transport.stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { transport.stop(); apply(result.song); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(changed == 0)
            }
        }
        .padding(20).frame(width: 640)
    }

    private func row(_ chord: MIDIVoicing.Change) -> some View {
        let pitches = chord.before + chord.after
        let low = (pitches.min() ?? 0) / 12 * 12
        let high = (pitches.max() ?? 0) / 12 * 12 + 11
        let beat = chord.tick / MIDIComposition.ticksPerBeat
        let tick = chord.tick % MIDIComposition.ticksPerBeat
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(chord.instrument).lineLimit(1)
                Text("\(beat / 4 + 1).\(beat % 4 + 1)" + (tick > 0 ? " +\(tick)t" : ""))
                    .foregroundStyle(.secondary).monospacedDigit()
            }.frame(width: 110, alignment: .leading)
            keyboard(chord.before, range: low...high, color: .orange)
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            keyboard(chord.after, range: low...high, color: .cyan)
        }
        .font(.caption)
    }

    private func keyboard(_ pitches: [Int], range: ClosedRange<Int>, color: Color) -> some View {
        let names = pitches.map(MIDINote.name).joined(separator: " ")
        let name = MIDIChord.matches(pitches).first?.name ?? ""
        return VStack(spacing: 4) {
            Text([name, names].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.8).help(names)
            Canvas { context, size in
                let width = size.width / Double(range.count / 12 * 7)
                for black in [false, true] {
                    var white = 0
                    for key in range {
                        let accidental = [1, 3, 6, 8, 10].contains(key % 12)
                        if accidental == black {
                            let w = black ? width * 0.62 : width
                            let x = Double(white) * width - (black ? w / 2 : 0)
                            let rect = CGRect(x: x, y: 0, width: max(1, w - 0.6), height: size.height * (black ? 0.61 : 1))
                            let fill = pitches.contains(key) ? color : (black ? Color.black : .white.opacity(0.8))
                            context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(fill))
                        }
                        if !accidental { white += 1 }
                    }
                }
            }
            .frame(height: 34)
        }.frame(width: 205)
    }
}
