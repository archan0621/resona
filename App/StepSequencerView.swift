import SwiftUI

struct StepPage: Equatable {
    let start: Int
    let division: Int
    let end: Int
    var count: Int { (end - start + division - 1) / division }

    init(tick: Int, division: Int, endTick: Int, length: Int = 16) {
        self.division = division
        let size = division * length
        start = max(0, min(endTick - 1, tick)) / size * size
        end = min(endTick, start + size)
    }

    func column(at tick: Int) -> Int? {
        guard (start..<end).contains(tick), (tick - start) % division == 0 else { return nil }
        return (tick - start) / division
    }

    struct Row {
        var velocities: [Int?]
        var muted = true
        var hits = 0
    }

    func include(_ note: MIDINote, at tick: Int, in rows: inout [Int: Row]) {
        guard let column = column(at: tick) else { return }
        if rows[note.pitch] == nil {
            rows[note.pitch] = Row(velocities: Array(repeating: nil, count: count))
        }
        let previous = rows[note.pitch]?.velocities[column]
        if previous == nil { rows[note.pitch]?.hits += 1 }
        rows[note.pitch]?.velocities[column] = max(note.velocity, previous ?? 0)
        if !note.isMuted { rows[note.pitch]?.muted = false }
    }

    func rows(_ notes: [MIDINote]) -> [Int: Row] {
        var rows = [Int: Row]()
        for note in notes { include(note, at: note.startTick, in: &rows) }
        return rows
    }

    func cells(_ notes: [MIDINote]) -> [Int: [Int?]] {
        rows(notes).mapValues(\.velocities)
    }
}

// One entry per editor. Unchanged arrays share storage across playhead updates.
final class StepPageCache {
    private struct Key: Equatable {
        let page: StepPage
        let trackID: UUID
        let drums: Bool
        let notes: [MIDINote]
        let regions: [MIDIRegion]?
    }

    final class Snapshot {
        let pitches: [Int]
        let rows: [Int: StepPage.Row]

        init(page: StepPage, track: MIDITrack) {
            var result = [Int: StepPage.Row]()
            pitches = StepVoice.pitches(track: track, range: page.start..<page.end) { note, tick in
                page.include(note, at: tick, in: &result)
            }
            rows = result
        }
    }

    private var entry: (key: Key, value: Snapshot)?

    func snapshot(page: StepPage, track: MIDITrack) -> Snapshot {
        let key = Key(page: page, trackID: track.id, drums: track.drums, notes: track.notes, regions: track.regionLayout)
        if let entry, entry.key == key { return entry.value }
        let result = Snapshot(page: page, track: track)
        entry = (key, result)
        return result
    }
}

struct StepFollow: Equatable {
    static let cellWidth: CGFloat = 24
    let page: StepPage
    let index: Int?
    let width: CGFloat

    func target(offset: CGFloat) -> Int? {
        guard let index, (0..<page.count).contains(index), width > 0,
              CGFloat(page.count) * Self.cellWidth > width else { return nil }
        let left = CGFloat(index) * Self.cellWidth
        if left >= offset - 0.5 && left + Self.cellWidth <= offset + width + 0.5 { return nil }
        // Leave room for subsequent hits rather than following one column at a time.
        let group = min(16, max(1, Int(width / Self.cellWidth)))
        return index / group * group
    }
}

struct StepSequencerView: View {
    @Binding var song: MIDIComposition
    let tick: Int
    let playing: Bool
    let audition: (Int) -> Void
    let editing: (Bool) -> Void
    @State private var cache = StepPageCache()
    @State private var offset: CGFloat = 0
    @State private var cursor: Int?
    @State private var division = 120
    @State private var pageLength = 16
    @State private var velocity = false
    @State private var extra = Set<Int>()
    @State private var frozenPitches: [Int]?
    @State private var editingPage: StepPage?

    var body: some View {
        let page = editingPage ?? StepPage(tick: cursor ?? tick, division: division, endTick: song.endTick, length: pageLength)
        let track = song.current
        let snapshot = cache.snapshot(page: page, track: track)
        let rows = snapshot.rows
        let primary = snapshot.pitches
        let pitches = frozenPitches ?? (primary + extra.subtracting(primary).sorted())
        let current = (page.start..<page.end).contains(tick) ? (tick - page.start) / page.division : nil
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
                Picker("Page Length", selection: $pageLength) {
                    ForEach([16, 32, 64], id: \.self) { Text("\($0) Steps").tag($0) }
                }.labelsHidden().frame(width: 92).help("Steps per page")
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
            .disabled(editingPage != nil)
            .controlSize(.small).padding(.horizontal, 10).frame(height: 35)
            Divider()
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 2) {
                    VStack(spacing: 2) {
                        Text("PITCH    /    STEPS")
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.leading, 12).frame(width: 206, height: 18, alignment: .leading)
                        ForEach(pitches, id: \.self) { pitch in
                            StepRowHeader(pitch: pitch, drums: track.drums, row: rows[pitch], count: page.count,
                                          audition: { audition(pitch) }, edit: { action in
                                editing(true)
                                action.apply(to: &song, page: page, pitch: pitch)
                                editing(false)
                            })
                            .disabled(editingPage != nil)
                        }
                    }
                    grid(page: page, pitches: pitches, rows: rows, current: current, drums: track.drums)
                        .frame(height: CGFloat(pitches.count) * 42 + 18)
                }
            }.background(Color(white: 0.07))
        }
        .background(Color(white: 0.15))
        .onChange(of: song.current.id) { extra.removeAll(); cursor = nil }
        .onDisappear { if frozenPitches != nil { editing(false) } }
    }

    private func grid(page: StepPage, pitches: [Int], rows: [Int: StepPage.Row], current: Int?, drums: Bool) -> some View {
        GeometryReader { proxy in
            let follow = StepFollow(page: page, index: cursor == nil ? current : 0, width: proxy.size.width)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    gridContent(page: page, pitches: pitches, rows: rows, current: current, drums: drums)
                        .frame(width: max(proxy.size.width, CGFloat(page.count) * StepFollow.cellWidth))
                        .onGeometryChange(for: CGFloat.self) { geometry in
                            -geometry.frame(in: .named("stepGrid")).minX
                        } action: { offset = $0 }
                }
                .coordinateSpace(name: "stepGrid")
                .onChange(of: follow, initial: true) {
                    guard editingPage == nil, let target = follow.target(offset: offset) else { return }
                    reader.scrollTo("step-\(target)", anchor: .leading)
                }
            }
        }
    }

    private func gridContent(page: StepPage, pitches: [Int], rows: [Int: StepPage.Row], current: Int?, drums: Bool) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                ForEach(0..<page.count, id: \.self) { index in
                    Text("\(index + 1)")
                        .font(.system(size: 10, weight: index % 4 == 0 ? .bold : .regular, design: .monospaced))
                        .foregroundStyle(current == index ? Color.cyan : .white.opacity(index % 4 == 0 ? 0.9 : 0.5))
                        .frame(maxWidth: .infinity).id("step-\(index)")
                }
            }.frame(height: 18)
            ForEach(pitches, id: \.self) { pitch in
                StepCellRow(velocities: rows[pitch]?.velocities ?? Array(repeating: nil, count: page.count),
                            activeStep: current, color: StepVoice.color(pitch: pitch, drums: drums),
                            velocityMode: velocity, pitchName: StepVoice.name(pitch: pitch, drums: drums),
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
                .opacity(rows[pitch]?.muted == true ? 0.56 : 1)
            }
        }
    }
}

private struct StepRowHeader: View {
    let pitch: Int
    let drums: Bool
    let row: StepPage.Row?
    let count: Int
    let audition: () -> Void
    let edit: (StepRowEdit) -> Void

    private var name: String { StepVoice.name(pitch: pitch, drums: drums) }
    private var color: Color { StepVoice.color(pitch: pitch, drums: drums) }
    private var muted: Bool { row?.muted == true }
    private var hits: Int { row?.hits ?? 0 }

    var body: some View {
        HStack(spacing: 3) {
            Button(action: audition) {
                HStack(spacing: 6) {
                    Image(systemName: StepVoice.symbol(pitch: pitch, drums: drums))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(color).frame(width: 23, height: 26)
                        .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                        Text("\(pitch)  ·  \(hits)/\(count)").font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.frame(height: 38).contentShape(Rectangle())
            }
            .accessibilityLabel("Audition " + name).help("Audition " + name)
            Button { edit(muted ? .unmute : .mute) } label: {
                Text("M").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(muted ? Color.black : .white)
                    .frame(width: 20, height: 21)
                    .background(muted ? Color.cyan : .white.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
            }
            .disabled(row == nil)
            .help(muted ? "Unmute steps on this page" : "Mute steps on this page")
            .accessibilityLabel((muted ? "Unmute " : "Mute ") + name)
            HStack(spacing: 0) {
                rotation(left: true)
                rotation(left: false)
            }
            .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
            .disabled(row == nil || count < 2)
            Menu { actions } label: {
                Image(systemName: "ellipsis").frame(width: 18, height: 21)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Edit steps on this page").accessibilityLabel("Edit " + name)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .frame(width: 206, height: 40)
        .background(Color(white: 0.16))
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 2) }
        .contextMenu { actions }
    }

    private func rotation(left: Bool) -> some View {
        Button { edit(left ? .rotateLeft : .rotateRight) } label: {
            Image(systemName: left ? "chevron.left" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .frame(width: 18, height: 21).contentShape(Rectangle())
        }
        .help(left ? "Rotate one step left" : "Rotate one step right")
        .accessibilityLabel("Rotate \(name) " + (left ? "left" : "right"))
    }

    @ViewBuilder private var actions: some View {
        Button("Randomize Steps") { edit(.randomize) }.disabled(row == nil || count < 2)
        Button("Reverse Steps") { edit(.reverse) }.disabled(row == nil || count < 2)
        Divider()
        Button("Fill Empty Steps") { edit(.fill) }.disabled(hits == count)
        Button("Clear Steps", role: .destructive) { edit(.clear) }.disabled(row == nil)
    }
}
