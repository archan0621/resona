import SwiftUI

struct StepPage: Equatable {
    let start: Int
    let division: Int
    let end: Int
    var count: Int { (end - start + division - 1) / division }

    init(tick: Int, division: Int, endTick: Int) {
        self.division = division
        let size = division * 16
        start = max(0, min(endTick - 1, tick)) / size * size
        end = min(endTick, start + size)
    }

    func cells(_ notes: [MIDINote]) -> [Int: [Int?]] {
        var rows = [Int: [Int?]]()
        for note in notes where (start..<end).contains(note.startTick) {
            let offset = note.startTick - start
            guard offset % division == 0 else { continue }
            let column = offset / division
            let value = max(note.velocity, rows[note.pitch]?[column] ?? 0)
            rows[note.pitch, default: Array(repeating: nil, count: count)][column] = value
        }
        return rows
    }
}

struct StepSequencerView: View {
    @Binding var song: MIDIComposition
    let tick: Int
    let playing: Bool
    let audition: (Int) -> Void
    let editing: (Bool) -> Void
    @State private var cursor: Int?
    @State private var division = 120
    @State private var velocity = false
    @State private var extra = Set<Int>()
    @State private var frozenPitches: [Int]?
    @State private var editingPage: StepPage?

    var body: some View {
        let page = editingPage ?? StepPage(tick: cursor ?? tick, division: division, endTick: song.endTick)
        let track = song.current
        let cells = page.cells(track.expandedNotes)
        let primary = StepVoice.pitches(track: track, range: page.start..<page.end)
        let pitches = frozenPitches ?? (primary + extra.subtracting(primary).sorted())
        let current = (page.start..<page.end).contains(tick) ? (tick - page.start) / division : nil
        VStack(spacing: 0) {
            HStack {
                Menu {
                    ForEach(0..<11, id: \.self) { octave in
                        Menu("Octave \(octave - 1)") {
                            ForEach((octave * 12)..<min(128, octave * 12 + 12), id: \.self) { pitch in
                                Button(StepVoice.name(pitch: pitch, drums: track.drums)) { extra.insert(pitch) }
                                    .disabled(pitches.contains(pitch))
                            }
                        }
                    }
                } label: { Image(systemName: "plus") }.fixedSize().accessibilityLabel("Add pitch row")
                Picker("Rate", selection: $division) {
                    ForEach([240,120,60], id: \.self) { Text("1/\(1920 / $0)").tag($0) }
                }.labelsHidden().frame(width: 74)
                Picker("Mode", selection: $velocity) {
                    Text("On / Off").tag(false)
                    Text("Velocity").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button { cursor = page.start - 1 } label: { Image(systemName: "chevron.left") }
                    .disabled(page.start == 0).accessibilityLabel("Previous steps")
                Button(song.meter.position(page.start)) { cursor = nil }.help("Follow playhead")
                    .foregroundStyle(cursor == nil ? Color.cyan : .primary)
                Button { cursor = page.end } label: { Image(systemName: "chevron.right") }
                    .disabled(page.end >= song.endTick).accessibilityLabel("Next steps")
            }
            .controlSize(.small).padding(.horizontal, 10).frame(height: 35)
            Divider()
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(spacing: 2) {
                    ForEach(pitches, id: \.self) { pitch in
                        let name = StepVoice.name(pitch: pitch, drums: track.drums)
                        let color = StepVoice.color(pitch: pitch, drums: track.drums)
                        HStack(spacing: 2) {
                            Button { audition(pitch) } label: {
                                HStack {
                                    Image(systemName: StepVoice.symbol(pitch: pitch, drums: track.drums))
                                        .foregroundStyle(color).frame(width: 28)
                                    Text(name).lineLimit(1)
                                    Spacer()
                                }.padding(.horizontal, 8).frame(width: 182, height: 40).background(.white.opacity(0.07))
                            }.buttonStyle(.plain).help("Audition " + name)
                            StepCellRow(velocities: cells[pitch] ?? Array(repeating: nil, count: page.count),
                                        activeStep: current, color: color, velocityMode: velocity, pitchName: name,
                                        change: { index, value in
                                let onset = page.start + index * page.division
                                StepGrid.apply(to: &song, pitch: pitch, tick: onset,
                                               length: min(page.division, page.end - onset), velocity: value)
                                if !playing && !velocity && value != nil { audition(pitch) }
                            }, editing: { began in
                                editingPage = began ? page : nil
                                frozenPitches = began ? pitches : nil
                                editing(began)
                            })
                            .frame(minWidth: CGFloat(page.count) * 24)
                        }.frame(height: 40)
                    }
                }.containerRelativeFrame(.horizontal) { width, _ in max(width, 184 + CGFloat(page.count) * 24) }
            }.background(Color(white: 0.07))
        }
        .background(Color(white: 0.15))
        .onChange(of: song.current.id) { extra.removeAll(); cursor = nil }
        .onDisappear { if frozenPitches != nil { editing(false) } }
    }
}
