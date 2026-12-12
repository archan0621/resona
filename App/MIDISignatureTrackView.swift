import SwiftUI

struct MIDISignatureTrackView: View {
    let song: MIDIComposition
    let view: ArrangementViewport
    let playhead: Int
    let set: (MIDIMeter?, Int) -> Void
    let move: (Int, Int) -> Void

    private struct Marker: Identifiable {
        let id: Int
        let meter: MIDIMeter
        let width: Double
    }

    private struct Entry: Identifiable {
        let id: Int
    }

    @State private var entry: Entry?
    @State private var moving: Int?
    @State private var destination: Int?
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

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "music.note").foregroundStyle(tint)
                Text("Signature").fontWeight(.semibold)
                Spacer(minLength: 0)
                Text(meter.at(cursor).title).monospacedDigit().foregroundStyle(tint)
                if let key = song.key(at: cursor) { Text(key.shortName).foregroundStyle(.secondary) }
                Button { editBar(at: cursor) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Set Time Signature at Playhead")
                    .help("Set the time signature at the start of this bar")
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .controlSize(.small).padding(.horizontal, 10).frame(width: 185, height: 34)
            .background(Color(white: 0.18))
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    drawGrid(in: &context, size: size)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { point in
                    editBar(at: meter.tick(atBar: view.bar(at: point.x)))
                }
                .help("Double-click a bar to add a time signature")
                ForEach(markers) { marker in
                    badge(marker.meter.title, width: marker.width)
                        .opacity(moving == marker.id ? 0.4 : 1)
                        .gesture(gesture(marker))
                        .contextMenu { menu(marker) }
                        .accessibilityLabel("Time signature \(marker.meter.title), bar \(meter.bar(at: marker.id) + 1)")
                        .accessibilityAction { entry = Entry(id: marker.id) }
                        .help("Click to edit · Drag to another bar · Right-click for options")
                        .offset(x: view.xForTick(marker.id), y: 2)
                }
                if let moving, let destination, moving != destination {
                    let x = view.xForTick(destination)
                    Rectangle().fill(valid(destination) ? tint : .red).frame(width: 2)
                        .offset(x: x).allowsHitTesting(false)
                    badge(meter.at(moving).title, width: 45)
                        .offset(x: min(x + 2, view.width - 45), y: 2).allowsHitTesting(false)
                }
                Rectangle().fill(.white).frame(width: 1)
                    .offset(x: view.xForTick(playhead)).allowsHitTesting(false)
            }
            .frame(width: view.width, height: 34)
            .background(tint.opacity(0.065)).clipped().contentShape(Rectangle())
        }
        .font(.caption).frame(height: 34)
        .overlay(alignment: .bottom) { Divider() }
        .sheet(item: $entry) { target in
            MeterEditor(meter: meter.at(target.id)) { signature in set(signature, target.id) }
        }
    }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        for bar in view.visible {
            let x = view.x(Double(bar))
            context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.14)))
        }
        for point in meter.changes {
            let x = view.xForTick(point.tick)
            if x >= 0, x < view.width {
                context.fill(Path(CGRect(x: x, y: 2, width: 1, height: 17)), with: .color(tint))
            }
        }
        var previous = -Double.infinity
        for event in song.keyChanges {
            let x = view.xForTick(event.tick)
            guard x >= 0, x < view.width, x - previous >= 28 else { continue }
            let label = Text(event.key.shortName).font(.caption2).foregroundColor(.white.opacity(0.85))
            context.draw(label, at: CGPoint(x: x + 5, y: 26), anchor: .leading)
            previous = x
        }
    }

    private func badge(_ title: String, width: Double) -> some View {
        Text(title).font(.caption.bold().monospacedDigit())
            .lineLimit(1).minimumScaleFactor(0.65)
            .frame(width: width, height: 17)
            .background(tint.opacity(0.2), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(tint)
            .contentShape(Rectangle())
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

    private func valid(_ tick: Int) -> Bool {
        tick > 0 && tick < song.endTick && !meter.changes.contains { $0.tick == tick }
    }

    private func gesture(_ marker: Marker) -> some Gesture {
        let drag = DragGesture(minimumDistance: 4).onChanged { value in
            guard marker.id > 0 else { return }
            moving = marker.id
            let x = view.xForTick(marker.id) + value.translation.width
            let bar = meter.range(ofBar: view.bar(at: x))
            let middle = view.xForTick(bar.lowerBound) + view.tickWidth(bar.count) / 2
            destination = x >= middle && bar.upperBound < song.endTick ? bar.upperBound : bar.lowerBound
        }.onEnded { _ in
            defer { moving = nil; destination = nil }
            guard marker.id > 0, let destination, valid(destination) else { return }
            move(marker.id, destination)
        }
        return drag.exclusively(before: TapGesture().onEnded { entry = Entry(id: marker.id) })
    }
}
