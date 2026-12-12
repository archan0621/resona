import SwiftUI

struct MIDIArpeggiate: Equatable {
    enum Order: String, CaseIterable {
        case up = "Up", down = "Down", bounce = "Up/Down"
        case outside = "Outside In", played = "As Played", random = "Random"
    }

    struct Output {
        let song: MIDIComposition
        let ids: Set<UUID>
        let originalIDs: Set<UUID>
        let events: [MIDINote]
    }

    enum Failure: LocalizedError, Equatable {
        case empty, tooMany, conflict, boundary

        var errorDescription: String? {
            switch self {
            case .empty: "Select notes on a pitched instrument track."
            case .tooMany: "This pattern exceeds 65,536 notes. Choose a slower rate or a shorter selection."
            case .boundary: "A selected note crosses its region or loop boundary. Extend the region or shorten that note first."
            case .conflict: "This pattern overlaps an unselected note of the same pitch. Reduce the octave range or change the selection."
            }
        }
    }

    var order = Order.up
    var rate = 120
    var octaves = 1
    var gate = 80
    var seed: UInt64 = 1

    func render(_ source: MIDIComposition, ids: Set<UUID>) throws -> Output {
        var song = source
        var originals = Set<UUID>()
        var output = [MIDINote]()
        var random = seed
        let step = max(1, rate)
        let length = max(1, (step * min(100, max(1, gate)) + 50) / 100)
        var capacity = 65_536
        for index in source.tracks.indices where !source.tracks[index].drums {
            let track = source.tracks[index]
            let events = track.notes.filter { ids.contains($0.id) }.sorted { $0.startTick < $1.startTick }
            guard !events.isEmpty else { continue }
            var cursor = 0
            var added = [MIDINote]()
            var replaced = Set<UUID>()
            for block in track.regions {
                while cursor < events.count && events[cursor].startTick < block.startTick { cursor += 1 }
                while cursor < events.count && events[cursor].startTick < block.sourceEnd {
                    // Restart at a fresh attack after every complete release, even across adjacent chords.
                    let first = cursor
                    let start = events[first].startTick
                    var end = start
                    repeat {
                        let event = events[cursor]
                        let release = event.startTick + event.durationTicks
                        guard release <= block.sourceEnd else { throw Failure.boundary }
                        end = max(end, release)
                        replaced.insert(event.id)
                        cursor += 1
                    } while cursor < events.count && events[cursor].startTick < end
                    let count = (end - start + step - 1) / step
                    // Limit projected playback too, including the last partial loop.
                    let cycles = block.durationTicks / block.sourceLength
                    let tail = block.durationTicks % block.sourceLength
                    let remaining = max(0, tail - (start - block.startTick))
                    let projected = count * cycles + min(count, (remaining + step - 1) / step)
                    guard projected <= capacity else { throw Failure.tooMany }
                    capacity -= projected
                    var held = [MIDINote]()
                    var next = first
                    var pattern = [MIDINote]()
                    for beat in 0..<count {
                        let tick = start + beat * step
                        let oldCount = held.count
                        held.removeAll { $0.startTick + $0.durationTicks <= tick }
                        let released = held.count != oldCount
                        let previous = next
                        while next < cursor && events[next].startTick <= tick {
                            let event = events[next]
                            if event.startTick + event.durationTicks > tick { held.append(event) }
                            next += 1
                        }
                        if released || previous != next { pattern = sequence(held) }
                        guard !pattern.isEmpty else { continue }
                        let position: Int
                        if order == .random {
                            random = random &* 6364136223846793005 &+ 1442695040888963407
                            position = Int((random >> 32) % UInt64(pattern.count))
                        } else {
                            position = beat % pattern.count
                        }
                        let voice = pattern[position]
                        let stop = min(end, voice.startTick + voice.durationTicks, tick + length)
                        added.append(MIDINote(pitch: voice.pitch, startTick: tick,
                                              durationTicks: stop - tick, velocity: voice.velocity))
                    }
                }
            }
            guard replaced.count == events.count else { throw Failure.boundary }
            guard !added.isEmpty else { continue }
            let untouched = track.notes.filter { !replaced.contains($0.id) }.sorted { $0.startTick < $1.startTick }
            var lastEnd = [Int: Int]()
            var next = 0
            for note in added {
                while next < untouched.count && untouched[next].startTick < note.startTick + note.durationTicks {
                    let other = untouched[next]
                    lastEnd[other.pitch] = max(lastEnd[other.pitch] ?? 0, other.startTick + other.durationTicks)
                    next += 1
                }
                if (lastEnd[note.pitch] ?? 0) > note.startTick { throw Failure.conflict }
            }
            song.tracks[index].notes = (untouched + added).sorted { $0.startTick < $1.startTick }
            originals.formUnion(replaced)
            output.append(contentsOf: added)
        }
        guard !output.isEmpty else { throw Failure.empty }
        return Output(song: song, ids: Set(output.map(\.id)), originalIDs: originals,
                      events: output.sorted { $0.startTick < $1.startTick })
    }

    private func sequence(_ held: [MIDINote]) -> [MIDINote] {
        var seen = Set<Int>()
        var voices = [MIDINote]()
        for octave in 0..<min(4, max(1, octaves)) {
            for var note in held {
                let pitch = note.pitch + octave * 12
                guard pitch <= 127, seen.insert(pitch).inserted else { continue }
                note.pitch = pitch
                voices.append(note)
            }
        }
        if order == .played { return voices }
        voices.sort { $0.pitch < $1.pitch }
        switch order {
        case .up, .random, .played: return voices
        case .down: return Array(voices.reversed())
        case .bounce: return voices + Array(voices.reversed())
        case .outside:
            return voices.indices.map { voices[$0.isMultiple(of: 2) ? voices.count - 1 - $0 / 2 : $0 / 2] }
        }
    }
}

struct MIDIArpeggiateView: View {
    let song: MIDIComposition
    let ids: Set<UUID>
    let apply: (MIDIComposition, Set<UUID>) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var transport = MIDITransport()
    @State private var settings = MIDIArpeggiate()
    @State private var output: MIDIArpeggiate.Output?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Arpeggiator", systemImage: "pianokeys").font(.title2.bold())
                Spacer()
                if settings.order == .random {
                    Button { settings.seed &+= 1 } label: { Label("Shuffle", systemImage: "shuffle") }
                }
                Button("Reset") { settings = MIDIArpeggiate() }
            }
            Picker("Order", selection: $settings.order) {
                ForEach(MIDIArpeggiate.Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                Picker("Rate", selection: $settings.rate) {
                    NoteDivisions()
                    Divider()
                    Text("1/4 dotted").tag(720)
                    Text("1/8 dotted").tag(360)
                    Text("1/16 dotted").tag(180)
                }.frame(width: 176)
                Spacer()
                Picker("Octaves", selection: $settings.octaves) {
                    ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
                }.pickerStyle(.segmented).frame(width: 220)
            }
            HStack {
                Text("Gate")
                Slider(value: Binding(get: { Double(settings.gate) }, set: { settings.gate = Int($0) }),
                       in: 1...100, step: 1).accessibilityLabel("Gate")
                Text("\(settings.gate)%").monospacedDigit().frame(width: 50, alignment: .trailing)
            }
            if let output {
                pattern(output)
                MIDITransformAudition(original: song, preview: output.song, ids: output.originalIDs,
                                      transport: transport, previewIDs: output.ids)
            } else {
                Text(failure ?? "Preparing pattern…").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 192)
            }
            Divider()
            HStack {
                Text("Apply replaces the selected pitched notes with editable MIDI notes.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Cancel") { transport.stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard let output else { return }
                    transport.stop()
                    apply(output.song, output.ids)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(output == nil)
            }
        }
        .padding(20).frame(width: 552)
        .onChange(of: settings, initial: true) { _, value in
            transport.stop()
            do {
                output = try value.render(song, ids: ids)
                failure = nil
            } catch {
                output = nil
                failure = error.localizedDescription
            }
        }
    }

    private func pattern(_ output: MIDIArpeggiate.Output) -> some View {
        let events = output.events.prefix(32)
        let start = events.first?.startTick ?? 0
        let end = (events.last?.startTick ?? 0) + settings.rate
        let pitches = Set(events.map(\.pitch)).sorted(by: >)
        return VStack(spacing: 6) {
            HStack {
                Text("\(output.originalIDs.count) → \(output.ids.count) notes").monospacedDigit()
                Spacer()
                Text(output.ids.count > 32 ? "First 32 notes" : "Pattern")
            }.font(.caption).foregroundStyle(.secondary)
            Canvas { context, size in
                let scale = size.width / Double(max(1, end - start))
                let height = size.height / Double(max(1, pitches.count))
                for event in events {
                    guard let row = pitches.firstIndex(of: event.pitch) else { continue }
                    let h = min(18, height * 0.8)
                    let x = Double(event.startTick - start) * scale
                    let y = (Double(row) + 0.5) * height
                    let width = max(1, Double(event.durationTicks) * scale)
                    let rect = CGRect(x: x, y: y - h / 2, width: width, height: h)
                    let color = Color.cyan.opacity(0.5 + Double(event.velocity) / 254)
                    context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(color))
                    if width > 32 && h >= 14 {
                        let label = Text(MIDINote.name(event.pitch)).font(.caption2.bold()).foregroundColor(.black)
                        context.draw(label, at: CGPoint(x: rect.midX, y: y))
                    }
                }
            }
            .padding(8).frame(height: 126).background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}
