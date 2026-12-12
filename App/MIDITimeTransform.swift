import SwiftUI

struct MIDITimeTransform: Equatable {
    enum Direction: String, CaseIterable {
        case forward = "Forward"
        case reverse = "Reverse Positions"
        case retrograde = "Retrograde"

        var hint: String {
            switch self {
            case .forward: "Scale note positions and lengths from the first selected attack."
            case .reverse: "Mirror attacks so chords stay together. Keep each note’s scaled length."
            case .retrograde: "Mirror entire notes. The last release becomes the first attack."
            }
        }
    }

    enum Failure: LocalizedError, Equatable {
        case empty
        case boundary(String)
        case overlap(String, Int)

        var errorDescription: String? {
            switch self {
            case .empty: "Select notes to transform."
            case .boundary(let track): "Notes would leave their region or loop source on \(track). Shorten the phrase or extend the region."
            case .overlap(let track, let pitch): "Overlapping \(MIDINote.name(pitch)) notes on \(track). Change the duration or selection."
            }
        }
    }

    var percent = 100
    var direction = Direction.forward

    func preview(_ song: MIDIComposition, ids: Set<UUID>) -> Result<MIDIComposition, Failure> {
        guard let group = RollNotes(song, ids: ids) else { return .failure(.empty) }
        guard direction != .forward || percent != 100 else { return .success(song) }
        let origin = group.ticks.lowerBound
        let last = group.lanes.values.flatMap { $0 }.map(\.startTick).max() ?? origin
        func scale(_ offset: Int) -> Int { (offset * min(400, max(25, percent)) + 50) / 100 }
        let span = max(1, scale(group.ticks.count))
        var result = song
        for (index, part) in song.tracks.enumerated() where group.lanes[part.id] != nil {
            let regions = part.regions
            var notes = part.notes
            var region = 0
            let order = notes.indices.filter { ids.contains(notes[$0].id) }
                .sorted { notes[$0].startTick < notes[$1].startTick }
            for i in order {
                let note = notes[i]
                while region < regions.count && regions[region].endTick <= note.startTick { region += 1 }
                guard region < regions.count else { return .failure(.boundary(part.title)) }
                let block = regions[region]
                // Round common endpoints together so linked attacks stay aligned.
                let start = scale(note.startTick - origin)
                let end = scale(note.startTick + note.durationTicks - origin)
                let duration = max(1, end - start)
                let offset: Int
                switch direction {
                case .forward: offset = min(start, span - duration)
                case .reverse: offset = scale(last - note.startTick)
                case .retrograde: offset = max(0, span - start - duration)
                }
                let tick = origin + offset
                guard block.ticks.contains(note.startTick), note.startTick + note.durationTicks <= block.sourceEnd,
                      block.startTick <= tick, tick + duration <= min(block.sourceEnd, song.endTick)
                else { return .failure(.boundary(part.title)) }
                notes[i].startTick = tick
                notes[i].durationTicks = duration
            }
            guard notes != part.notes else { continue }
            // Protect other voices even when a long, unselected note spans many attacks.
            var allEnds = [Int: Int]()
            var selectedEnds = [Int: Int]()
            for note in notes.sorted(by: { $0.startTick < $1.startTick }) {
                let selected = ids.contains(note.id)
                let prior = selected ? allEnds[note.pitch] : selectedEnds[note.pitch]
                if let prior, prior > note.startTick { return .failure(.overlap(part.title, note.pitch)) }
                let end = note.startTick + note.durationTicks
                allEnds[note.pitch] = max(allEnds[note.pitch] ?? 0, end)
                if selected { selectedEnds[note.pitch] = end }
            }
            var edited = part
            edited.notes = notes
            if part.regionLayout == nil, edited.regions != regions { edited.regionBars = part.length }
            result.tracks[index] = edited
        }
        return .success(result)
    }
}

struct MIDITimeTransformView: View {
    let song: MIDIComposition
    let ids: Set<UUID>
    let apply: (MIDIComposition) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var settings = MIDITimeTransform()
    @StateObject private var transport = MIDITransport()

    var body: some View {
        let result = settings.preview(song, ids: ids)
        let preview = try? result.get()
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Time Transform", systemImage: "arrow.left.and.right").font(.title2.bold())
                Spacer()
                Button("Reset") { settings = MIDITimeTransform() }
            }
            Picker("Direction", selection: $settings.direction) {
                ForEach(MIDITimeTransform.Direction.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Text(settings.direction.hint).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Double Speed") { settings.percent = 50 }
                Button("Original Speed") { settings.percent = 100 }
                Button("Half Speed") { settings.percent = 200 }
                Spacer()
                Stepper("Duration  \(settings.percent)%", value: $settings.percent, in: 25...400)
                    .monospacedDigit()
            }
            Slider(value: Binding(get: { Double(settings.percent) },
                                  set: { settings.percent = Int($0.rounded()) }), in: 25...400, step: 1)
                .accessibilityLabel("Phrase Duration")
                .accessibilityValue("\(settings.percent)%")
                .tint(.cyan)
            timeline(preview)
            if case .failure(let issue) = result {
                Label(issue.localizedDescription, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            MIDITransformAudition(original: song, preview: preview ?? song, ids: ids, transport: transport)
                .disabled(preview == nil)
            HStack {
                Spacer()
                Button("Cancel") { transport.stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard let preview else { return }
                    transport.stop()
                    apply(preview)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(preview == nil || preview == song)
            }
        }
        .padding(20).frame(width: 560)
    }

    private func timeline(_ preview: MIDIComposition?) -> some View {
        let before = song.tracks.flatMap(\.notes).filter { ids.contains($0.id) }
        let after = preview?.tracks.flatMap(\.notes).filter { ids.contains($0.id) } ?? []
        let start = before.map(\.startTick).min() ?? 0
        let low = before.map(\.pitch).min() ?? 0
        let high = before.map(\.pitch).max() ?? 0
        let original = (before.map { $0.startTick + $0.durationTicks }.max() ?? start) - start
        let edited = (after.map { $0.startTick + $0.durationTicks }.max() ?? start) - start
        let span = max(original, edited, 1)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Original · \(original) ticks").foregroundStyle(.secondary)
                Spacer()
                if preview != nil { Text("Preview · \(edited) ticks").foregroundStyle(.cyan) }
            }.font(.caption.monospacedDigit())
            Canvas { context, size in
                let scale = size.width / Double(span)
                let half = size.height / 2
                let row = (half - 8) / Double(high - low + 1)
                let meter = song.meter
                let first = meter.beat(at: start)
                let last = meter.beat(at: start + span)
                let spacing = max(1, (last - first + 15) / 16)
                for beat in stride(from: first, through: last, by: spacing) {
                    let tick = meter.tick(atBeat: beat)
                    guard tick >= start else { continue }
                    context.fill(Path(CGRect(x: Double(tick - start) * scale, y: 0, width: 1, height: size.height)),
                                 with: .color(.gray.opacity(0.24)))
                    earliest = tick + spacing
                }
                context.fill(Path(CGRect(x: 0, y: half, width: size.width, height: 1)), with: .color(.gray.opacity(0.4)))
                for (index, notes) in [before, after].enumerated() {
                    for note in notes {
                        let height = max(1, min(9, row * 0.85))
                        let y = Double(index) * half + 4 + (Double(high - note.pitch) + 0.5) * row
                        let rect = CGRect(x: Double(note.startTick - start) * scale, y: y - height / 2,
                                          width: max(1, Double(note.durationTicks) * scale - 1), height: height)
                        context.fill(Path(roundedRect: rect, cornerRadius: 2),
                                     with: .color(index == 0 ? .gray : .cyan))
                    }
                }
            }
            .padding(8).frame(height: 152).background(.black.opacity(0.26), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("Original and transformed notes")
            .accessibilityValue("\(original) to \(edited) ticks")
        }
    }
}
