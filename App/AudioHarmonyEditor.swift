import SwiftUI

struct AudioHarmonyRequest: Identifiable, Sendable {
    let id = UUID()
    let stem: AudioStem
    let region: AudioRegion
    let tempoMap: MIDITempoMap
    var meter: MIDIMeter = .common
}

struct AudioHarmonyEditor: View {
    let request: AudioHarmonyRequest
    let existing: [ChordBlock]
    let existingKey: MIDIKeySignature?
    let guide: (MIDIKeySignature) -> Void
    let apply: ([ChordBlock], MIDIKeySignature?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var result: AudioHarmony?
    @State private var failure: String?
    @State private var excluded = Set<UUID>()
    @State private var key: MIDIKeySignature?
    @State private var writeKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Analyze Chords & Key", systemImage: "waveform").font(.title2.bold())
                Spacer()
                Text("\(request.tempoMap.bpm(at: request.region.startTick)) BPM").monospacedDigit().foregroundStyle(.secondary)
            }
            Text(request.stem.name).lineLimit(1).truncationMode(.middle)
            Divider()
            if let result {
                results(result)
            } else {
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                } else {
                    ProgressView("Analyzing audio…").frame(maxWidth: .infinity)
                }
                HStack {
                    Spacer()
                    Button(failure == nil ? "Cancel" : "Close") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(22).frame(width: 468)
        .task {
            let input = request
            let worker = Task.detached(priority: .userInitiated) {
                try AudioHarmony.analyze(input.stem, region: input.region, tempoMap: input.tempoMap)
            }
            do {
                let data = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                key = data.keys.first?.key
                result = data
            } catch is CancellationError {
                return
            } catch { failure = error.localizedDescription }
        }
    }

    private func beats(in ticks: Range<Int>) -> Double {
        var start = ticks.lowerBound
        var count = 0.0
        for change in request.meter.changes where change.tick > start {
            if change.tick >= ticks.upperBound { break }
            count += Double(change.tick - start) / Double(request.meter.at(start).beatTicks)
            start = change.tick
        }
        return count + Double(ticks.upperBound - start) / Double(request.meter.at(start).beatTicks)
    }

    private func results(_ data: AudioHarmony) -> some View {
        let blocks = data.chords.filter { !excluded.contains($0.id) }
        var cursor = 0
        let overlaps = blocks.contains { block in
            while cursor < existing.count && existing[cursor].endTick <= block.startTick { cursor += 1 }
            return cursor < existing.count && existing[cursor].startTick < block.endTick
        }
        let replacesKey = writeKey && existingKey != nil && existingKey != key
        return VStack(alignment: .leading, spacing: 12) {
            if !data.keys.isEmpty {
                Picker("Estimated Key", selection: $key) {
                    ForEach(data.keys) { item in
                        Text(item.key.name).tag(Optional(item.key))
                    }
                }
                Toggle("Set key at region start", isOn: $writeKey)
                if replacesKey, let existingKey {
                    Text("This will replace \(existingKey.name) at the region start.")
                        .foregroundStyle(.orange).font(.caption)
                }
            }
            if data.chords.isEmpty {
                Text("No clear chords found. Try a sustained piano or guitar part.").foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("\(blocks.count) of \(data.chords.count) chords selected").font(.headline)
                    Spacer()
                    Button(blocks.isEmpty ? "Select All" : "Deselect All") {
                        excluded = blocks.isEmpty ? [] : Set(data.chords.map(\.id))
                    }.controlSize(.small)
                }
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(data.chords) { chord in
                            Toggle(isOn: Binding(get: { !excluded.contains(chord.id) }, set: { value in
                                if value { excluded.remove(chord.id) } else { excluded.insert(chord.id) }
                            })) {
                                HStack {
                                    Text(request.meter.position(chord.startTick)).monospacedDigit().frame(width: 92, alignment: .leading)
                                    Text(chord.chord.name).bold().foregroundStyle(.cyan)
                                    Spacer()
                                    Text(String(format: "%.2f beats", beats(in: chord.ticks)))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 8).frame(height: 27)
                            .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }.frame(height: min(216, CGFloat(data.chords.count) * 29))
            }
            if overlaps {
                Text("Selected chords will replace overlapping sections of the chord track.")
                    .foregroundStyle(.orange).font(.caption)
            }
            Divider()
            HStack {
                if let key {
                    Button("Use in Piano Roll") { guide(key); dismiss() }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(overlaps || replacesKey ? "Replace" : "Apply") {
                    apply(blocks, writeKey ? key : nil)
                    dismiss()
                }
                .disabled(blocks.isEmpty && !writeKey)
            }
        }
    }
}
