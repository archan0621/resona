import SwiftUI

struct MIDISignatureTrackView: View {
    @Environment(\.trackHeaderWidth) private var headerWidth
    let song: MIDIComposition
    let view: ArrangementViewport
    let playhead: Int
    let set: (MIDIMeter?, Int) -> Void
    let move: (Int, Int) -> Void
    let editKey: (Int) -> Void
    let setKey: (MIDIKeySignature?, Int) -> Void
    let moveKey: (Int, Int) -> Void

    private enum Row { case time, key }

    private struct Drag {
        let row: Row
        let source: Int
        let destination: Int
        let title: String
    }

    private struct Marker: Identifiable {
        let id: Int
        let meter: MIDIMeter
        let width: Double
    }

    private struct Entry: Identifiable {
        let id: Int
    }

    @State private var entry: Entry?
    @State private var drag: Drag?
    @State private var hoveredKeyTick: Int?
    private let keyTint = Color(red: 0.55, green: 0.81, blue: 0.94)
    private let tint = Color(red: 0.92, green: 0.78, blue: 0.46)
    private var meter: MIDIMeter { song.meter }
    private var cursor: Int { min(song.endTick - 1, max(0, playhead)) }

    private var markers: [Marker] {
        let changes = [MIDIMeterChange(tick: 0, meter: meter.at(0))] + meter.changes
        return changes.indices.compactMap { i in
            let point = changes[i]
            let x = view.xForTick(point.tick)
            guard x >= 0, x < view.width else { return nil }
            let next = i + 1 < changes.count ? view.xForTick(changes[i + 1].tick) : view.width
            let width = min(45, min(next, view.width) - x)
            guard width >= 12 else { return nil }
            return Marker(id: point.tick, meter: point.meter, width: width)
        }
    }

    private var visibleKeys: [KeyChange] {
        var last = -Double.infinity
        return song.keyChanges.filter { point in
            let x = view.xForTick(point.tick)
            guard x >= 0, x + 12 <= view.width, x - last >= 30 else { return false }
            last = x
            return true
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "music.note").foregroundStyle(tint)
                Text("Signature").fontWeight(.semibold)
                Spacer(minLength: 0)
                Text(meter.at(cursor).title).monospacedDigit().foregroundStyle(tint)
                Button { editKey(meter.tick(atBar: meter.bar(at: cursor))) } label: {
                    Text(song.key(at: cursor)?.shortName ?? "—").foregroundStyle(keyTint)
                }
                .buttonStyle(.plain).accessibilityLabel("Set Key Signature at Playhead")
                .help("Set the key signature at the start of this bar")
                Button { editBar(at: cursor) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Set Time Signature at Playhead")
                    .help("Set the time signature at the start of this bar")
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .controlSize(.small).padding(.horizontal, 10).frame(width: headerWidth, height: 34)
            .background(Color(white: 0.18))
            ZStack(alignment: .topLeading) {
                Canvas { context, size in drawGrid(in: &context, size: size) }
                    .allowsHitTesting(false)
                VStack(spacing: 0) {
                    timeRow
                    keyRow
                }
                if let drag, drag.source != drag.destination {
                    let x = view.xForTick(drag.destination)
                    let color = drag.row == .time ? tint : keyTint
                    Rectangle().fill(valid(drag) ? color : .red).frame(width: 2)
                        .offset(x: x).allowsHitTesting(false)
                    badge(drag.title, width: 45, row: drag.row)
                        .offset(x: max(0, min(x + 2, view.width - 45)), y: drag.row == .time ? 1 : 19)
                        .allowsHitTesting(false)
                }
                Rectangle().fill(.white).frame(width: 1)
                    .offset(x: view.xForTick(playhead)).allowsHitTesting(false)
            }
            .frame(width: view.width, height: 34)
            .background(tint.opacity(0.065)).clipped().contentShape(Rectangle())
        }
        .font(.caption).frame(height: 34)
        .overlay(alignment: .bottom) { Divider() }
        .onChange(of: view) { _, _ in hoveredKeyTick = nil }
        .sheet(item: $entry) { target in
            MeterEditor(meter: meter.at(target.id)) { signature in set(signature, target.id) }
        }
    }

    private var timeRow: some View {
        ZStack(alignment: .leading) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { point in editBar(at: barStart(at: point.x)) }
                .help("Double-click a bar to add a time signature")
            ForEach(markers) { marker in
                badge(marker.meter.title, width: marker.width, row: .time)
                    .opacity(drag?.row == .time && drag?.source == marker.id ? 0.4 : 1)
                    .gesture(gesture(.time, source: marker.id, title: marker.meter.title))
                    .contextMenu { menu(marker) }
                    .accessibilityLabel("Time signature \(marker.meter.title), bar \(meter.bar(at: marker.id) + 1)")
                    .accessibilityAction { entry = Entry(id: marker.id) }
                    .help("Click to edit · Drag to another bar · Right-click for options")
                    .offset(x: view.xForTick(marker.id))
            }
        }
        .frame(width: view.width, height: 18)
        .contentShape(Rectangle())
    }

    private var keyRow: some View {
        let target = hoveredKeyTick ?? meter.tick(atBar: meter.bar(at: cursor))
        return ZStack(alignment: .leading) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { point in editKey(barStart(at: point.x)) }
                .onContinuousHover { phase in
                    // Retain the bar while the pointer is inside its contextual menu.
                    if case .active(let location) = phase {
                        let tick = barStart(at: location.x)
                        if tick != hoveredKeyTick { hoveredKeyTick = tick }
                    }
                }
                .contextMenu { keyMenu(at: target) }
                .help("Double-click to set a key signature · Right-click for major and minor keys")
            ForEach(visibleKeys, id: \.tick) { point in
                let x = view.xForTick(point.tick)
                badge(point.key.shortName, width: min(29, view.width - x), row: .key)
                    .opacity(drag?.row == .key && drag?.source == point.tick ? 0.4 : 1)
                    .gesture(gesture(.key, source: point.tick, title: point.key.shortName))
                    .contextMenu { keyMenu(at: point.tick) }
                    .accessibilityLabel("Key signature \(point.key.name), \(meter.position(point.tick))")
                    .accessibilityAction { editKey(point.tick) }
                    .accessibilityAction(named: "Delete Key Signature") { setKey(nil, point.tick) }
                    .help("\(point.key.name) · Click to edit · Drag to move · Right-click to change or delete")
                    .offset(x: x)
            }
        }
        .frame(width: view.width, height: 16)
        .background(keyTint.opacity(0.045))
        .contentShape(Rectangle())
    }

    private func barStart(at x: Double) -> Int { meter.tick(atBar: view.bar(at: x)) }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        for bar in view.visible {
            let x = view.x(Double(bar))
            context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.14)))
        }
        for point in meter.changes {
            let x = view.xForTick(point.tick)
            if x >= 0, x < view.width {
                context.fill(Path(CGRect(x: x, y: 1, width: 1, height: 16)), with: .color(tint))
            }
        }
        for event in song.keyChanges {
            let x = view.xForTick(event.tick)
            guard x >= 0, x < view.width else { continue }
            context.fill(Path(CGRect(x: x, y: 19, width: 1, height: 14)), with: .color(keyTint.opacity(0.7)))
        }
    }

    private func badge(_ title: String, width: Double, row: Row) -> some View {
        let color = row == .time ? tint : keyTint
        return Text(title).font(row == .time ? .caption.bold().monospacedDigit() : .caption2.bold())
            .lineLimit(1).minimumScaleFactor(0.65)
            .frame(width: width, height: row == .time ? 16 : 14)
            .background(color.opacity(0.2), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(color)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private func keyMenu(at tick: Int) -> some View {
        let existing = song.keyChanges.first { $0.tick == tick }?.key
        Button(existing == nil ? "Add Key Signature…" : "Edit Key Signature…") { editKey(tick) }
        ForEach([false, true], id: \.self) { minor in
            Menu(minor ? "Minor" : "Major") {
                ForEach(MIDIKeySignature.choices(minor: minor), id: \.self) { key in
                    Button { setKey(key, tick) } label: {
                        if key == existing { Label(key.name, systemImage: "checkmark") }
                        else { Text(key.name) }
                    }
                }
            }
        }
        if existing != nil {
            Divider()
            Button("Delete Key Signature") { setKey(nil, tick) }
        }
    }

    @ViewBuilder
    private func menu(_ marker: Marker) -> some View {
        Button("Edit Time Signature…") { entry = Entry(id: marker.id) }
        Menu("Time Signature") {
            ForEach(MIDIMeter.presets, id: \.self) { signature in
                Button { set(signature, marker.id) } label: {
                    if signature == marker.meter { Label(signature.title, systemImage: "checkmark") }
                    else { Text(signature.title) }
                }
            }
        }
        Divider()
        Button("Delete Time Signature") { set(nil, marker.id) }.disabled(marker.id == 0)
    }

    private func editBar(at tick: Int) {
        entry = Entry(id: meter.tick(atBar: meter.bar(at: tick)))
    }

    private func valid(_ drag: Drag) -> Bool {
        let tick = drag.destination
        guard tick != drag.source, (0..<song.endTick).contains(tick) else { return false }
        switch drag.row {
        case .time: return tick > 0 && !meter.changes.contains { $0.tick == tick }
        case .key: return !song.keyChanges.contains { $0.tick == tick }
        }
    }

    private func gesture(_ row: Row, source: Int, title: String) -> some Gesture {
        let moveGesture = DragGesture(minimumDistance: 4).onChanged { value in
            guard row == .key || source > 0 else { return }
            let x = view.xForTick(source) + value.translation.width
            let bar = meter.range(ofBar: view.bar(at: x))
            let middle = view.xForTick(bar.lowerBound) + view.tickWidth(bar.count) / 2
            let target = x >= middle && bar.upperBound < song.endTick ? bar.upperBound : bar.lowerBound
            drag = Drag(row: row, source: source, destination: target, title: title)
        }.onEnded { _ in
            defer { drag = nil }
            guard let active = drag, valid(active) else { return }
            switch active.row {
            case .time: move(active.source, active.destination)
            case .key: moveKey(active.source, active.destination)
            }
        }
        return moveGesture.exclusively(before: TapGesture().onEnded {
            if row == .key { editKey(source) }
            else { entry = Entry(id: source) }
        })
    }
}
