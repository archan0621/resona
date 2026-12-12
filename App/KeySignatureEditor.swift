import SwiftUI

struct KeyAnalysis: Identifiable {
    enum Source: String, CaseIterable {
        case project = "Project", track = "Track", selection = "Selection", chords = "Chords"
    }

    let id = UUID()
    let playhead: Int
    let target: Int?
    let meter: MIDIMeter
    let changes: [KeyChange]
    let selectionStart: Int?
    let candidates: [Source: [KeyEstimate]]

    init(song: MIDIComposition, playhead: Int, notes: Set<UUID>, time: Range<Int>?, regions: Set<RegionKey>,
         target: Int? = nil) {
        meter = song.meter
        self.playhead = min(song.endTick - 1, max(0, playhead))
        self.target = target.map { min(song.endTick - 1, max(0, $0)) }
        changes = song.keyChanges
        var sources: [Source: [KeyEstimate]] = [.project: song.keyEstimates]
        let track = song.current
        if !track.drums { sources[.track] = KeyEstimate.rank(track.playbackNotes) }
        if !song.chords.isEmpty { sources[.chords] = KeyEstimate.rank(song.chords.flatMap { $0.notes() }) }
        if !notes.isEmpty && !track.drums {
            let events = track.notes.filter { notes.contains($0.id) }
            selectionStart = events.map(\.startTick).min()
            sources[.selection] = KeyEstimate.rank(events)
        } else if let time, !track.drums {
            selectionStart = time.lowerBound
            sources[.selection] = KeyEstimate.rank(track.clipped(to: time))
        } else if let group = MIDIRegionGroup(song, selection: regions) {
            selectionStart = group.ticks.lowerBound
            sources[.selection] = group.excerpt(in: song)?.keyEstimates
        } else {
            selectionStart = nil
        }
        candidates = sources
    }
}

struct KeySignatureEditor: View {
    let analysis: KeyAnalysis
    let apply: (MIDIKeySignature?, Int) -> Void
    let guide: (MIDIKeySignature) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var source = KeyAnalysis.Source.project
    @State private var selected: MIDIKeySignature
    @State private var tick = 0

    init(analysis: KeyAnalysis, apply: @escaping (MIDIKeySignature?, Int) -> Void,
         guide: @escaping (MIDIKeySignature) -> Void) {
        self.analysis = analysis
        self.apply = apply
        self.guide = guide
        let initial = analysis.changes.last { $0.tick <= (analysis.target ?? analysis.playhead) }
        _tick = State(initialValue: analysis.target ?? initial?.tick ?? 0)
        _selected = State(initialValue: initial?.key ?? analysis.candidates[.project]?.first?.key
                          ?? MIDIKeySignature(fifths: 0, minor: false))
    }

    private var positions: [Int] {
        var ticks = Set(analysis.changes.map(\.tick))
        ticks.insert(0)
        ticks.insert(analysis.playhead)
        if let target = analysis.target { ticks.insert(target) }
        if let start = analysis.selectionStart { ticks.insert(start) }
        return ticks.sorted()
    }

    private func location(_ tick: Int) -> String {
        let time = analysis.meter.position(tick)
        if tick == 0 { return "Project Start" }
        if tick == analysis.selectionStart { return "Selection · " + time }
        if tick == analysis.playhead { return "Playhead · " + time }
        return time
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Key Signature").font(.title2.bold())
                Spacer()
                Text(selected.name).font(.title2).foregroundStyle(.cyan)
            }
            Picker("Analyze", selection: $source) {
                ForEach(KeyAnalysis.Source.allCases.filter { analysis.candidates[$0] != nil }, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }.pickerStyle(.segmented).labelsHidden()
            let estimates = analysis.candidates[source] ?? []
            VStack(alignment: .leading, spacing: 6) {
                if estimates.isEmpty {
                    Text("Analysis needs at least three different pitch classes. Drum notes are excluded.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(estimates.prefix(3)) { estimate in
                        Button { selected = estimate.key } label: {
                            HStack {
                                Image(systemName: selected == estimate.key ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected == estimate.key ? Color.cyan : .secondary)
                                Text(estimate.key.name).frame(width: 98, alignment: .leading)
                                ProgressView(value: estimate.coverage).tint(.cyan)
                                Text(estimate.coverage, format: .percent.precision(.fractionLength(0)))
                                    .monospacedDigit().frame(width: 45, alignment: .trailing)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("Choose " + estimate.key.name)
                    }
                    Text("Percentages show the share of note duration within each scale.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.frame(height: 98)
            Divider()
            HStack {
                Picker("Key", selection: $selected) {
                    ForEach(MIDIKeySignature.choices(minor: selected.minor), id: \.self) { key in
                        Text(key.tonic).tag(key)
                    }
                }.frame(width: 110)
                Picker("Mode", selection: Binding(get: { selected.minor }, set: { minor in
                    if let key = MIDIKeySignature.choices(minor: minor).first(where: { $0.root == selected.root }) {
                        selected = key
                    }
                })) {
                    Text("Major").tag(false)
                    Text("Minor").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
            HStack {
                Picker("Start", selection: $tick) {
                    ForEach(positions, id: \.self) { time in
                        let current = analysis.changes.first { $0.tick == time }
                        Text(location(time) + (current.map { " · " + $0.key.shortName } ?? "")).tag(time)
                    }
                }
                Button("Remove") { apply(nil, tick); dismiss() }
                    .disabled(!analysis.changes.contains { $0.tick == tick })
            }
            Text("Setting a key leaves the notes unchanged. Use Scale Quantize to change pitches.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Use in Piano Roll") { guide(selected); dismiss() }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set Key") { apply(selected, tick); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 448)
    }
}
