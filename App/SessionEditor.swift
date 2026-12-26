import SwiftUI
import Combine

struct SessionEditor: View {
    let song: MIDIComposition
    let selection: Range<Int>?
    let tick: Int
    let playing: Bool
    let showChords: () -> Void
    let commit: (SessionArrangement, [MIDINote], Bool) -> Void
    @StateObject private var player = MIDITransport()
    @State private var settings = SessionSettings()
    @State private var notes = [MIDINote]()
    @State private var cursor = 0
    @State private var anchor = 0
    @State private var length = 4
    @State private var withSong = true
    @State private var failure: String?
    @State private var revision = 0
    @State private var looping = false
    private let gold = Color(red: 1, green: 0.74, blue: 0.21)
    private let clock = Timer.publish(every: 1/30, on: .main, in: .common).autoconnect()

    private var range: Range<Int> {
        if let selection, !selection.isEmpty, selection.lowerBound >= 0, selection.upperBound <= song.endTick {
            return selection
        }
        if song.current.session != nil, let region = song.current.regions.first { return region.ticks }
        if length == 0 { return 0..<song.endTick }
        let start = min(anchor, song.bars - 1)
        return song.meter.tick(atBar: start)..<song.meter.tick(atBar: min(song.bars, start + length))
    }

    private var arrangement: SessionArrangement {
        SessionArrangement(ticks: range, meter: song.meter, chords: song.chords, settings: settings)
    }

    private var replacing: Bool {
        song.current.session?.role == settings.role && song.current.regions.count == 1 &&
            song.current.regions.first?.ticks == range
    }

    private func stop() {
        looping = false
        player.stop()
    }

    private func audition() {
        guard !notes.isEmpty, !playing else { stop(); return }
        var mix = song
        guard mix.commitSession(arrangement, notes: notes, replace: replacing) else {
            stop()
            failure = "Could not prepare this performance."
            return
        }
        if !withSong {
            mix.tracks = [mix.current]
            mix.active = 0
            mix.stems = []
        }
        mix.current.muted = false
        if mix.soloing { mix.current.solo = true }
        do {
            try player.play(mix, cycle: range, resumeAt: range.contains(cursor) ? cursor : range.lowerBound)
            looping = true
            failure = nil
        } catch {
            stop()
            failure = error.localizedDescription
        }
    }

    private func refresh() {
        failure = nil
        notes = arrangement.generate()
        if !range.contains(cursor) { cursor = range.lowerBound }
        if notes.isEmpty { stop() }
        if looping { revision &+= 1 }
    }

    private func load() {
        stop()
        anchor = max(0, song.meter.bar(at: tick))
        if let saved = song.current.session { settings = saved }
        cursor = range.lowerBound
        refresh()
    }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            VStack(spacing: 10) {
                header
                HStack(spacing: 16) {
                    SessionPad(intensity: $settings.intensity, complexity: $settings.complexity)
                        .frame(minWidth: 186, idealWidth: 230, maxWidth: 270)
                    pattern
                    controls.frame(width: 162)
                }.containerRelativeFrame(.vertical) { height, _ in min(190, max(135, height - 105)) }
                footer
            }
            .padding(14)
            .containerRelativeFrame(.horizontal) { size, _ in max(800, size) }
        }
        .background(Color(white: 0.145))
        .tint(gold)
        .onAppear { load() }
        .onChange(of: song.current.id) { load() }
        .onChange(of: song.current.session) { load() }
        .onChange(of: arrangement) { refresh() }
        .onChange(of: withSong) { if looping { audition() } }
        .onChange(of: song) { if looping { revision &+= 1 } }
        .onChange(of: playing) { if playing { stop() } }
        .onReceive(clock) { _ in
            guard player.isPlaying else { return }
            player.update()
            cursor = player.tick(bpm: song.bpm)
        }
        .task(id: revision) {
            guard looping else { return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            if looping { audition() }
        }
        .onDisappear { stop() }
    }

    private var header: some View {
        HStack {
            Picker("Player", selection: $settings.role) {
                ForEach(SessionRole.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 342)
            Picker("Style", selection: $settings.style) {
                ForEach(SessionStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.frame(width: 150)
            Spacer()
            if selection == nil && song.current.session == nil {
                Picker("Length", selection: $length) {
                    ForEach([1, 2, 4, 8, 16], id: \.self) { Text("\($0) bars").tag($0) }
                    Text("Project").tag(0)
                }.labelsHidden().frame(width: 100)
                Button { anchor = song.meter.bar(at: tick) } label: { Image(systemName: "arrow.right.to.line") }
                    .help("Start at the playhead bar").disabled(length == 0)
            }
            Button("Chord Track", action: showChords)
        }
    }

    private var pattern: some View {
        VStack(spacing: 7) {
            HStack {
                Text("\(song.meter.position(range.lowerBound)) – \(song.meter.position(range.upperBound))")
                    .monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Text("Variation \(settings.variation + 1)").foregroundStyle(gold)
                Button { settings.variation = (settings.variation + 1) % 8 } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }.accessibilityLabel("Regenerate").help("Regenerate")
            }
            if notes.isEmpty {
                VStack {
                    Text(settings.role == .drums ? "Select a longer range" : "Add chords in this range to generate a part.")
                    if settings.role != .drums { Button("Show Chord Track", action: showChords) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 7))
            } else {
                SessionPreview(notes: notes, ticks: range, tick: playing ? tick : cursor,
                               role: settings.role, meter: song.meter) { value in
                    cursor = value
                    if looping { audition() }
                }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 13) {
            slider("Fills", $settings.fills)
            slider("Swing", $settings.swing)
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>) -> some View {
        VStack(spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
            }
            Slider(value: value, in: 0...1).accessibilityLabel(title)
        }
    }

    private var footer: some View {
        HStack {
            Button { if looping { stop() } else { audition() } } label: {
                Label(looping ? "Stop Preview" : "Preview", systemImage: looping ? "stop.fill" : "play.fill")
            }.disabled(playing || notes.isEmpty)
            Toggle("With Project", isOn: $withSong).toggleStyle(.checkbox)
            Text(failure ?? (playing ? "Stop playback to preview" : "\(notes.count) notes"))
                .foregroundStyle(failure == nil ? Color.secondary : .orange).lineLimit(1)
            Spacer()
            if replacing {
                Button("Update Region") { stop(); commit(arrangement, notes, true) }.disabled(notes.isEmpty)
            }
            Button { stop(); commit(arrangement, notes, false) } label: {
                Label("Add MIDI Track", systemImage: "plus")
                    .fontWeight(.medium).foregroundStyle(.black)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(gold, in: RoundedRectangle(cornerRadius: 6))
            }.buttonStyle(.plain).disabled(notes.isEmpty).opacity(notes.isEmpty ? 0.45 : 1)
        }
    }
}
