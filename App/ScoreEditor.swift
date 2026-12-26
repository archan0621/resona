import SwiftUI
import UniformTypeIdentifiers

enum ScoreOutput: String, CaseIterable {
    case pdf = "Export Score as PDF…"
    case xml = "Export MusicXML…"
    case print = "Print Score…"

    @MainActor func perform(song: MIDIComposition, title: String, bars: Range<Int>, flats: Bool) throws {
        if self == .xml {
            let panel = NSSavePanel()
            panel.title = rawValue
            panel.nameFieldStringValue = title + ".musicxml"
            if let type = UTType(filenameExtension: "musicxml") { panel.allowedContentTypes = [type] }
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let data = try ScoreXML.data(song: song, title: title, bars: bars, preferFlats: flats)
            try data.write(to: url, options: .atomic)
        } else {
            try ScorePrint.export(song: song, title: title, bars: bars, preferFlats: flats, printNow: self == .print)
        }
    }
}

struct ScoreEditor: View {
    @Binding var song: MIDIComposition
    let tick: Int
    let selection: Set<UUID>
    let select: (Set<UUID>) -> Void
    let play: (Int) -> Void
    let seek: (Int) -> Void
    let remove: () -> Void
    let output: (ScoreOutput, Range<Int>) -> Void
    @Binding var flats: Bool
    @State private var cache = ScoreIndexCache()
    @State private var duration = 480
    @State private var division = 120
    @State private var draw = false
    @State private var width = 420.0
    @State private var follow = true
    @State private var hoverPitch: Int?
    @GestureState private var marquee: CGRect?
    private var bar: Int { song.meter.bar(at: min(max(0, tick), song.endTick - 1)) }

    var body: some View {
        let index = cache.index(for: song)
        VStack(spacing: 0) {
            controls
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    LazyHStack(spacing: 0) {
                        ForEach(0..<song.bars, id: \.self) { number in
                            measure(number, notes: index.byBar[number]).id(number)
                        }
                    }
                }
                .background(Color.white)
                .defaultScrollAnchor(UnitPoint(x: 0, y: 0.5))
                .onAppear { proxy.scrollTo(bar, anchor: .center) }
                .onChange(of: bar) { if follow { proxy.scrollTo(bar, anchor: .center) } }
                .onChange(of: follow) { if follow { proxy.scrollTo(bar, anchor: .center) } }
            }
            HStack {
                Text(song.current.title).lineLimit(1)
                Divider().frame(height: 12)
                Text(draw ? "Click to insert · Option adds a sharp or flat" : "Drag empty staff to select · Shift to add · Click to seek")
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let hoverPitch { Text(MIDINote.name(hoverPitch)) }
                Text("\(selection.count) selected")
            }.font(.caption).padding(.horizontal, 10).frame(height: 23)
        }
        .background(Color(white: 0.14))
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Menu("File") {
                ForEach(ScoreOutput.allCases, id: \.self) { type in
                    Button(type.rawValue) { output(type, 0..<song.bars) }
                }
                Divider()
                Menu("Current Bar") {
                    ForEach(ScoreOutput.allCases, id: \.self) { type in
                        Button(type.rawValue) { output(type, bar..<(bar + 1)) }
                    }
                }
            }.fixedSize()
            Menu("Edit") {
                Button("Select All Notes on Track") { select(Set(song.current.notes.map(\.id))) }
                Divider()
                Group {
                    Button("Transpose Up") { move(1) }
                    Button("Transpose Down") { move(-1) }
                    Button("Set Length to Chosen Value") {
                        ScoreEditing.resize(in: &song, ids: selection, duration: duration)
                    }
                    Button("Delete Notes", role: .destructive, action: remove)
                }.disabled(selection.isEmpty)
            }.fixedSize()
            Picker("Score Tool", selection: $draw) {
                Image(systemName: "cursorarrow").accessibilityLabel("Select").tag(false)
                Image(systemName: "pencil").accessibilityLabel("Draw").tag(true)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            Picker("Length", selection: $duration) {
                ForEach([1920, 960, 720, 480, 360, 240, 120, 60], id: \.self) { length in
                    Text(length == 720 ? "1/4 ·" : length == 360 ? "1/8 ·" : "1/\(1920 / length)").tag(length)
                }
            }.frame(width: 113)
            Picker("Snap", selection: $division) {
                ForEach([480, 240, 160, 120, 80, 60, 30], id: \.self) { step in
                    Text(step == 160 ? "1/8 T" : step == 80 ? "1/16 T" : "1/\(1920 / step)").tag(step)
                }
            }.frame(width: 110)
            Button(flats ? "♭" : "♯") { flats.toggle() }
                .font(.title3).help("Choose flat or sharp spelling")
            Spacer(minLength: 0)
            Toggle(isOn: $follow) { Image(systemName: "arrow.right.to.line") }
                .toggleStyle(.button).help("Follow Playhead")
            Slider(value: $width, in: 320...960).frame(width: 100).accessibilityLabel("Measure width")
        }.padding(.horizontal, 10).frame(height: 36).controlSize(.small)
    }

    private func move(_ amount: Int) {
        if ScoreEditing.move(in: &song, ids: selection, ticks: 0, semitones: amount),
           let note = song.current.notes.first(where: { selection.contains($0.id) }) { play(note.pitch) }
    }

    private func measure(_ number: Int, notes: [MIDINote]) -> some View {
        let ticks = song.meter.range(ofBar: number)
        let events = ScoreMeasure(notes: notes, ticks: ticks, meter: song.meter, preferFlats: flats).events
        let glyphs = ScoreGlyph.arrange(events: events, ticks: ticks, width: width, flats: flats)
        let origin = CGFloat(number) * width
        func box(_ drag: DragGesture.Value) -> CGRect? {
            let a = drag.startLocation, b = drag.location
            guard !draw, hypot(a.x - b.x, a.y - b.y) >= 4,
                  !glyphs.contains(where: { $0.event.id != nil && hypot($0.center.x - a.x, $0.center.y - a.y) <= 9 })
            else { return nil }
            return CGRect(x: origin + min(a.x, b.x), y: min(a.y, b.y),
                          width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: -2, dy: -2)
        }
        return ScoreBar(song: song, bar: number, width: width, preferFlats: flats,
                        notes: notes, selection: selection, suppliedGlyphs: glyphs)
            .overlay(alignment: .topLeading) {
                if let marquee, marquee.minX < origin + width, marquee.maxX >= origin {
                    let left = max(origin, marquee.minX)
                    Rectangle().fill(Color.blue.opacity(0.18))
                        .overlay(Rectangle().stroke(Color.blue, lineWidth: 1))
                        .frame(width: min(origin + width, marquee.maxX) - left, height: marquee.height)
                        .offset(x: left - origin, y: marquee.minY)
                        .allowsHitTesting(false)
                }
                if tick >= ticks.lowerBound && tick < ticks.upperBound {
                    Rectangle().fill(Color.blue.opacity(0.6)).frame(width: 1, height: 230)
                        .offset(x: ScoreLayout.x(tick: tick, ticks: ticks, width: width), y: 145)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($marquee) { drag, state, _ in state = box(drag) }
                .onEnded { drag in
                    let flags = NSEvent.modifierFlags
                    if let rect = box(drag) {
                        let ids = cache.index(for: song).selection(in: rect, width: width, meter: song.meter, flats: flats)
                        select(flags.contains(.shift) ? selection.union(ids) : ids)
                        return
                    }
                    let start = drag.startLocation
                    let finish = drag.location
                    let hit = glyphs.compactMap { glyph -> (ScoreGlyph, CGFloat)? in
                        guard glyph.event.id != nil else { return nil }
                        let distance = hypot(glyph.center.x - start.x, glyph.center.y - start.y)
                        return distance <= 9 ? (glyph, distance) : nil
                    }.min { $0.1 < $1.1 }?.0
                    let target = ScoreLayout.tick(x: finish.x, ticks: ticks, width: width, division: division)
                    if let hit, let id = hit.event.id, let pitch = hit.event.pitch {
                        if flags.contains(.shift) { select(selection.symmetricDifference([id])); return }
                        let ids: Set<UUID> = selection.contains(id) ? selection : [id]
                        select(ids)
                        let delta = drag.translation
                        if abs(delta.width) >= 4 || abs(delta.height) >= 4 {
                            let from = ScoreLayout.pitch(y: hit.center.y - 100)
                            let to = ScoreLayout.pitch(y: hit.center.y + delta.height - 100)
                            let steps = Int((delta.width / (width - 102) * Double(ticks.count) / Double(division)).rounded())
                            ScoreEditing.move(in: &song, ids: ids, ticks: steps * division, semitones: to - from)
                        }
                        play(song.current.notes.first { $0.id == id }?.pitch ?? pitch)
                    } else if draw && start.x >= 65 {
                        let altered = flags.contains(.option) ? (flats ? -1 : 1) : 0
                        let pitch = min(127, max(0, ScoreLayout.pitch(y: finish.y - 100) + altered))
                        if let id = ScoreEditing.insert(into: &song, tick: target, pitch: pitch,
                                                        duration: duration, velocity: 96) {
                            select([id])
                            play(pitch)
                        }
                    } else {
                        select([])
                        seek(target)
                    }
                })
            .onContinuousHover { phase in
                if case .active(let point) = phase { hoverPitch = ScoreLayout.pitch(y: point.y - 100) }
                else { hoverPitch = nil }
            }
            .accessibilityChildren {
                ScoreAccessibility(glyphs: glyphs, selection: selection, select: { select([$0]) },
                                   transpose: { id, delta in
                    select([id])
                    if ScoreEditing.move(in: &song, ids: [id], ticks: 0, semitones: delta),
                       let note = song.current.notes.first(where: { $0.id == id }) { play(note.pitch) }
                })
            }
            .accessibilityLabel("Score bar \(number + 1)")
            .accessibilityValue(notes.count == 1 ? "1 note" : "\(notes.count) notes")
            .accessibilityAction(named: "Go to bar") { seek(ticks.lowerBound) }
    }
}
