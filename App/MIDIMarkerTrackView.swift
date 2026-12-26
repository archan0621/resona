import SwiftUI

struct MIDIMarkerTrackView: View {
    @Environment(\.trackHeaderWidth) private var headerWidth
    let song: MIDIComposition
    let view: ArrangementViewport
    let playhead: Int
    let selected: Int?
    let snap: ArrangementSnap
    let division: Int
    let select: (Int) -> Void
    let seek: (Int) -> Void
    let cycle: (Int) -> Void
    let set: (String?, Int) -> Void
    let move: (Int, Int, Bool) -> Void
    let selectRange: (Int) -> Void
    let export: (Int) -> Void

    private struct Segment: Identifiable {
        let marker: MIDIMarker
        let index: Int
        let x: Double
        let width: Double

        var id: Int { marker.tick }
        var title: String { marker.title(index: index) }
        var badgeWidth: Double { max(17, Double(String(index + 1).count) * 7 + 6) }

        // A marker's label is editable. The unused part of its span can hold a new marker.
        var labelWidth: Double {
            let font = NSFont.systemFont(ofSize: 11, weight: .medium)
            return min(width, badgeWidth + 17 + ceil((title as NSString).size(withAttributes: [.font: font]).width))
        }
    }

    private struct Preview {
        let source: Int
        let tick: Int
        let copy: Bool
        let valid: Bool
    }

    private let accent = Color(red: 0.96, green: 0.73, blue: 0.44)
    private let colors = [
        Color(red: 0.77, green: 0.54, blue: 0.34),
        Color(red: 0.74, green: 0.46, blue: 0.37),
        Color(red: 0.72, green: 0.59, blue: 0.38),
        Color(red: 0.70, green: 0.48, blue: 0.42)
    ]
    @State private var preview: Preview?
    @State private var renaming: MIDIMarker?
    @State private var name = ""

    private var cursor: Int { min(song.endTick - 1, max(0, playhead)) }

    private func firstIndex(at tick: Int) -> Int {
        var low = 0
        var high = song.markers.count
        while low < high {
            let mid = (low + high) / 2
            if song.markers[mid].tick < tick { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func marker(at tick: Int) -> MIDIMarker? {
        let index = firstIndex(at: tick)
        guard index < song.markers.count, song.markers[index].tick == tick else { return nil }
        return song.markers[index]
    }

    private var segments: [Segment] {
        let start = max(0, firstIndex(at: Int(view.tick(at: 0))) - 1)
        let limit = firstIndex(at: Int(ceil(view.tick(at: view.width))))
        return (start..<limit).compactMap { index in
            let point = song.markers[index]
            let end = index + 1 < song.markers.count ? song.markers[index + 1].tick : song.endTick
            let x = max(0, view.xForTick(point.tick))
            let width = min(view.width, view.xForTick(end)) - x
            guard width > 0 else { return nil }
            return Segment(marker: point, index: index, x: x, width: width)
        }
    }

    var body: some View {
        let visible = segments
        HStack(spacing: 0) {
            header
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    for bar in view.visible {
                        let rect = CGRect(x: view.x(Double(bar)), y: 0, width: 1, height: size.height)
                        context.fill(Path(rect), with: .color(.white.opacity(0.13)))
                    }
                    for segment in visible where segment.width < 2 {
                        let rect = CGRect(x: segment.x, y: 2, width: 1, height: 24)
                        context.fill(Path(rect), with: .color(accent))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { point in add(at: snapped(point.x)) }
                .help("Double-click to add a marker")
                if song.markers.isEmpty {
                    Text("Double-click to add a marker")
                        .foregroundStyle(.secondary).padding(.leading, 10).allowsHitTesting(false)
                }
                ForEach(visible.filter { $0.width >= 2 }) { segment in
                    cell(segment).offset(x: segment.x)
                }
                if let preview { indicator(preview).allowsHitTesting(false) }
                Rectangle().fill(.white).frame(width: 1)
                    .offset(x: view.xForTick(playhead)).allowsHitTesting(false)
            }
            .frame(width: view.width, height: 28)
            .background(accent.opacity(0.055)).clipped().contentShape(Rectangle())
        }
        .frame(height: 28)
        .font(.caption)
        .overlay(alignment: .bottom) { Divider() }
        .sheet(item: $renaming) { point in renameEditor(point) }
    }

    private var header: some View {
        let previous = firstIndex(at: cursor) - 1
        let next = firstIndex(at: cursor + 1)
        return HStack(spacing: 5) {
            Image(systemName: "flag.fill").foregroundStyle(accent)
            Text("Marker").fontWeight(.semibold).fixedSize()
            Spacer(minLength: 0)
            Button { if previous >= 0 { seek(song.markers[previous].tick) } } label: {
                Image(systemName: "chevron.left").frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.borderless).disabled(previous < 0).accessibilityLabel("Previous Marker").help("Go to previous marker")
            Button { if next < song.markers.count { seek(song.markers[next].tick) } } label: {
                Image(systemName: "chevron.right").frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.borderless).disabled(next >= song.markers.count).accessibilityLabel("Next Marker").help("Go to next marker")
            Button { add(at: cursor) } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add Marker at Playhead").help("Add a marker at the playhead")
        }
        .controlSize(.small).padding(.horizontal, 10).frame(width: headerWidth, height: 28)
        .background(Color(white: 0.18))
    }

    private func cell(_ segment: Segment) -> some View {
        let active = selected == segment.id
        let shade = colors[segment.index % colors.count]
        let shape = RoundedRectangle(cornerRadius: 3)
        return HStack(spacing: 5) {
            if segment.width >= segment.badgeWidth + 6 {
                Text(String(segment.index + 1))
                    .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                    .frame(width: segment.badgeWidth, height: 16)
                    .foregroundStyle(Color(white: 0.14))
                    .background(accent.opacity(active ? 1 : 0.83), in: RoundedRectangle(cornerRadius: 4))
            }
            if segment.width >= segment.badgeWidth + 29 {
                Text(segment.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
        }
        .padding(.horizontal, min(5, segment.width / 2))
        .frame(width: max(1, segment.width - 1), height: 23, alignment: .leading)
        .background(shade.opacity(active ? 0.72 : 0.40), in: shape)
        .overlay(shape.strokeBorder(active ? accent : shade.opacity(0.6), lineWidth: 1))
        .clipped().contentShape(Rectangle())
        .opacity(preview?.source == segment.id && preview?.copy == false ? 0.5 : 1)
        .gesture(gesture(segment))
        .contextMenu {
            Button("Rename Marker…") { rename(segment.marker) }
            Button("Go to Marker") { seek(segment.id) }
            Button("Cycle Marker") { cycle(segment.id) }
            Button("Select Marker Range") { selectRange(segment.id) }
            Button("Export Marker as MIDI…") { export(segment.id) }
            Divider()
            Button("Delete Marker") { set(nil, segment.id) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(segment.title)
        .accessibilityValue(song.meter.position(segment.id))
        .accessibilityAddTraits(active ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { select(segment.id) }
        .accessibilityAction(named: "Go to Marker") { seek(segment.id) }
        .accessibilityAction(named: "Cycle Marker") { cycle(segment.id) }
        .accessibilityAction(named: "Select Marker Range") { selectRange(segment.id) }
        .accessibilityAction(named: "Export Marker as MIDI…") { export(segment.id) }
        .accessibilityAction(named: "Rename Marker") { rename(segment.marker) }
        .help("\(segment.title) · Double-click name to rename · ⌥ click to jump · ⇧ click to cycle · ⌥ drag to copy")
    }

    private func gesture(_ segment: Segment) -> some Gesture {
        let drag = DragGesture(minimumDistance: 4).onChanged { value in
            let copy = preview?.copy ?? NSEvent.modifierFlags.contains(.option)
            let x = view.xForTick(segment.id) + value.translation.width
            let target = snapped(x)
            preview = Preview(source: segment.id, tick: target, copy: copy, valid: marker(at: target) == nil)
        }.onEnded { _ in
            defer { preview = nil }
            guard let preview, preview.valid else { return }
            move(preview.source, preview.tick, preview.copy)
        }
        let double = SpatialTapGesture(count: 2).onEnded { tap in
            if tap.location.x <= segment.labelWidth { rename(segment.marker) }
            else { add(at: snapped(segment.x + tap.location.x)) }
        }
        // Match modifiers on the click itself, before waiting for a possible double-click.
        let jump = TapGesture().modifiers(.option).onEnded { seek(segment.id) }
        let loop = TapGesture().modifiers(.shift).onEnded { cycle(segment.id) }
        let single = TapGesture().onEnded { select(segment.id) }
        let clicks = jump.exclusively(before: loop).exclusively(before: double.exclusively(before: single))
        return drag.exclusively(before: clicks)
    }

    private func indicator(_ preview: Preview) -> some View {
        let x = view.xForTick(preview.tick)
        let color = preview.valid ? accent : Color.red
        let action = preview.valid ? (preview.copy ? "Copy" : "Move") : "Occupied"
        return ZStack(alignment: .leading) {
            Rectangle().fill(color).frame(width: 2).offset(x: x)
            Text(action + " · " + song.meter.position(preview.tick))
                .font(.caption.monospacedDigit()).lineLimit(1)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(color)
                .offset(x: max(0, min(x + 4, view.width - 134)))
        }
    }

    private func snapped(_ x: Double) -> Int {
        view.snappedTick(at: x, snap: snap, division: division)
    }

    private func add(at tick: Int) {
        if let point = marker(at: tick) { rename(point) }
        else { set("", tick) }
    }

    private func rename(_ point: MIDIMarker) {
        name = point.name
        renaming = point
    }

    private func renameEditor(_ point: MIDIMarker) -> some View {
        let placeholder = "Marker " + String(firstIndex(at: point.tick) + 1)
        return VStack(alignment: .leading, spacing: 14) {
            Text("Rename Marker").font(.headline)
            TextField(placeholder, text: $name)
                .accessibilityLabel("Marker Name")
                .onChange(of: name) { _, value in
                    if value.utf8.count > 255 { name = MIDIMarker.clean(value) }
                }
            Text("Leave blank to use the marker number.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { renaming = nil }.keyboardShortcut(.cancelAction)
                Button("Rename") {
                    set(MIDIMarker.clean(name), point.tick)
                    renaming = nil
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 320)
    }
}
