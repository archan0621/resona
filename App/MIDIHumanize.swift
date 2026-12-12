import SwiftUI

struct MIDIHumanize: Equatable {
    var timing = 12
    var velocity = 8
    var length = 12
    var seed: UInt64 = 1

    // Keep each note's three random draws independent of selection and traversal order.
    private struct Draws {
        var state: UInt64

        init(_ id: UUID, seed: UInt64) {
            state = withUnsafeBytes(of: id.uuid) { bytes in
                bytes.reduce(seed) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
            }
        }

        mutating func offset(_ amount: Int) -> Int {
            // SplitMix64, converted to a signed unit interval.
            state &+= 0x9e3779b97f4a7c15
            var x = state
            x = (x ^ (x >> 30)) &* 0xbf58476d1ce4e5b9
            x = (x ^ (x >> 27)) &* 0x94d049bb133111eb
            x ^= x >> 31
            let unit = Double(x >> 11) / 9_007_199_254_740_992
            return Int(((unit * 2 - 1) * Double(amount)).rounded())
        }
    }

    func preview(_ song: MIDIComposition, ids: Set<UUID>) -> MIDIComposition {
        guard !ids.isEmpty, timing != 0 || velocity != 0 || length != 0 else { return song }
        var result = song
        for (trackIndex, part) in song.tracks.enumerated() where part.notes.contains(where: { ids.contains($0.id) }) {
            var notes = part.notes
            let order = notes.indices.sorted { notes[$0].startTick < notes[$1].startTick }
            let blocks = part.regions
            var blockIndex = 0
            var next = [Int: Int]()
            var limits = [Int: Int]()
            for i in order.reversed() {
                let note = notes[i]
                if let tick = next[note.pitch] { limits[i] = tick }
                next[note.pitch] = note.startTick
            }
            var previous = [Int: Int]()
            for i in order {
                var note = notes[i]
                let pitch = note.pitch
                defer { previous[pitch] = max(previous[pitch] ?? 0, note.startTick + note.durationTicks) }
                guard ids.contains(note.id) else { continue }
                while blockIndex < blocks.count && blocks[blockIndex].endTick <= note.startTick { blockIndex += 1 }
                guard blockIndex < blocks.count else { break }
                let block = blocks[blockIndex]
                guard (block.startTick..<block.sourceEnd).contains(note.startTick) else { continue }
                var draws = Draws(note.id, seed: seed)
                let movement = draws.offset(timing)
                note.velocity = min(127, max(1, note.velocity + draws.offset(velocity)))
                // Preserve existing overlaps, but don't introduce new ones on repeated keys.
                let low = max(block.startTick, previous[pitch] ?? 0)
                let high = min(block.sourceEnd, limits[i] ?? block.sourceEnd)
                if low <= note.startTick && note.startTick + note.durationTicks <= high {
                    note.durationTicks = min(high - note.startTick, max(1, note.durationTicks + draws.offset(length)))
                    note.startTick = min(high - note.durationTicks, max(low, note.startTick + movement))
                }
                notes[i] = note
            }
            if notes != part.notes { result.tracks[trackIndex].notes = notes }
        }
        return result
    }
}

struct MIDIHumanizeView: View {
    let song: MIDIComposition
    let ids: Set<UUID>
    let apply: (MIDIComposition) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var settings = MIDIHumanize()

    private struct Row: Identifiable {
        let before: MIDINote
        let after: MIDINote
        let track: String
        var id: UUID { before.id }
    }

    private func rows(_ preview: MIDIComposition) -> [Row] {
        var rows = [Row]()
        for (index, track) in song.tracks.enumerated() {
            let title = track.title
            for (i, note) in track.notes.enumerated() where ids.contains(note.id) {
                rows.append(Row(before: note, after: preview.tracks[index].notes[i], track: title))
            }
        }
        return rows.sorted { $0.before.startTick < $1.before.startTick }
    }

    var body: some View {
        let preview = settings.preview(song, ids: ids)
        let notes = rows(preview)
        let changed = notes.filter { $0.before != $0.after }.count
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Humanize").font(.title2.bold())
                Spacer()
                Text("\(changed) of \(notes.count) changed").foregroundStyle(.secondary)
                Button { settings.seed &+= 1 } label: {
                    Label("Roll Again", systemImage: "dice")
                }
                .help("Try another variation without changing the amounts")
            }
            VStack(spacing: 8) {
                control("Position", $settings.timing, limit: 120)
                control("Velocity", $settings.velocity, limit: 64)
                control("Length", $settings.length, limit: 240)
            }
            Divider()
            HumanizeAudition(original: song, preview: preview, ids: ids, settings: settings)
            HStack {
                Text("Original → Preview").frame(width: 150, alignment: .leading)
                Text("Position (ticks)").frame(width: 145)
                Text("Velocity").frame(width: 85)
                Text("Length (ticks)").frame(width: 125)
            }
            .font(.caption.bold()).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(notes) { row in
                        HStack {
                            Text(MIDINote.name(row.before.pitch)).frame(width: 38, alignment: .leading)
                            Text(row.track).lineLimit(1).frame(width: 104, alignment: .leading)
                            comparison(row.before.startTick, row.after.startTick).frame(width: 145)
                            comparison(row.before.velocity, row.after.velocity).frame(width: 85)
                            comparison(row.before.durationTicks, row.after.durationTicks).frame(width: 125)
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .font(.callout.monospacedDigit())
            .frame(height: 164)
            .background(.black.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Button("Reset") { settings = MIDIHumanize() }
                Text("Variation \(settings.seed)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    apply(preview)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(changed == 0)
            }
        }
        .padding(20)
        .frame(width: 602)
    }

    private func comparison(_ before: Int, _ after: Int) -> some View {
        HStack(spacing: 4) {
            Text("\(before)").foregroundStyle(.secondary)
            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
            Text("\(after)").foregroundStyle(before == after ? Color.secondary : .cyan)
        }
    }

    private func control(_ title: String, _ amount: Binding<Int>, limit: Int) -> some View {
        HStack {
            Text(title).frame(width: 70, alignment: .leading)
            Slider(value: Binding(get: { Double(amount.wrappedValue) }, set: { amount.wrappedValue = Int($0.rounded()) }),
                   in: 0...Double(limit), step: 1)
                .accessibilityLabel(title)
                .tint(.cyan)
            Text("±\(amount.wrappedValue)" + (title == "Velocity" ? "" : " ticks"))
                .monospacedDigit().frame(width: 80, alignment: .trailing)
        }
    }
}

private struct HumanizeAudition: View {
    let original: MIDIComposition
    let preview: MIDIComposition
    let ids: Set<UUID>
    let settings: MIDIHumanize
    @StateObject private var transport = MIDITransport()
    @State private var active: MIDIComposition?
    @State private var modified = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                auditionButton("Original", usePreview: false)
                auditionButton("Preview", usePreview: true)
                Spacer()
                Label("Loop Selected Notes", systemImage: "repeat")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(.red)
            }
        }
        .onChange(of: settings) { _, _ in stop() }
        .onDisappear { stop() }
    }

    private func auditionButton(_ title: String, usePreview: Bool) -> some View {
        let playing = transport.isPlaying && modified == usePreview
        return Button {
            if playing { stop() } else { play(usePreview) }
        } label: {
            Label(title, systemImage: playing ? "stop.fill" : "play.fill")
                .frame(width: 90)
        }
        .tint(playing ? Color.green : nil)
        .accessibilityValue(playing ? "Playing" : "Stopped")
        .disabled(ids.isEmpty)
    }

    private func stop() {
        transport.stop()
        active = nil
        errorMessage = nil
    }

    private func play(_ usePreview: Bool) {
        errorMessage = nil
        guard let before = RollNotes(original, ids: ids),
              let after = RollNotes(preview, ids: ids) else { return }
        let selection = usePreview ? after : before
        var song = usePreview ? preview : original
        song.stems = []
        song.tracks = song.tracks.compactMap { track in
            guard let events = selection.lanes[track.id] else { return nil }
            var part = track
            part.accompaniment = nil
            part.regionLayout = nil
            part.notes = events
            part.muted = false
            part.solo = false
            return part
        }
        song.active = 0
        do {
            if let active, transport.isPlaying {
                try transport.synchronize(from: active, to: song)
            } else {
                // Use one cycle for both versions so a moved attack never shifts the comparison clock.
                let beat = MIDIComposition.ticksPerBeat
                let start = min(before.ticks.lowerBound, after.ticks.lowerBound) / beat * beat
                let end = (max(before.ticks.upperBound, after.ticks.upperBound) + beat - 1) / beat * beat
                try transport.play(song, cycle: start..<end)
            }
            active = song
            modified = usePreview
        } catch {
            stop()
            errorMessage = error.localizedDescription
        }
    }
}
