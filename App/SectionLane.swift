import SwiftUI

struct SectionLane: View {
    @Environment(\.trackHeaderWidth) private var headerWidth
    let song: MIDIComposition
    let view: ArrangementViewport
    let selected: UUID?
    let select: (UUID) -> Void
    let cycle: (UUID) -> Void
    let edit: (SectionEdit) -> Void

    private struct Preview {
        let id: UUID
        let bar: Int
        let label: String
        let action: SectionEdit?
    }

    @GestureState private var preview: Preview?
    @State private var renaming: SongSection?
    @State private var name = ""
    @State private var deleting: SongSection?

    private var canAdd: Bool { (song.sections.last?.end ?? 0) < 1024 }

    var body: some View {
        HStack(spacing: 0) {
            header
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    for bar in view.visible {
                        let rect = CGRect(x: view.x(Double(bar)), y: 0, width: 1, height: size.height)
                        context.fill(Path(rect), with: .color(.white.opacity(0.12)))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { if canAdd { edit(.add) } }
                .contextMenu { Button("Add Section") { edit(.add) }.disabled(!canAdd) }
                if song.sections.isEmpty {
                    Text("Double-click to add a section").foregroundStyle(.secondary)
                        .padding(.leading, 10).allowsHitTesting(false)
                }
                ForEach(song.sections) { section in
                    let left = max(0, view.x(Double(section.start)))
                    let end = view.x(Double(section.end))
                    let width = min(view.width, end) - left
                    if width > 0 {
                        cell(section, left: left, width: width, edgeVisible: end <= view.width)
                            .offset(x: left)
                    }
                }
                if let preview { indicator(preview).allowsHitTesting(false) }
            }
            .frame(width: view.width, height: 34)
            .background(Color.white.opacity(0.035)).clipped()
        }
        .frame(height: 34).font(.caption)
        .overlay(alignment: .bottom) { Divider() }
        .sheet(item: $renaming) { renameEditor($0) }
        .alert("Delete section and its contents?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { section in
            Button("Delete Section and Contents", role: .destructive) { edit(.delete(section.id)) }
            Button("Cancel", role: .cancel) {}
        } message: { section in
            Text("This removes “\(section.name)” and its music from bars \(section.start + 1)–\(section.end). To keep the music, choose Remove Section Only.")
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "rectangle.split.3x1.fill").foregroundStyle(.mint)
            Text("Arrangement").fontWeight(.semibold)
            Spacer(minLength: 0)
            if !song.sections.isEmpty {
                Menu {
                    ForEach(song.sections) { section in
                        Menu("\(section.start + 1) · \(section.name)") { actions(section) }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Section Actions")
            }
            Button { edit(.add) } label: { Image(systemName: "plus") }
                .disabled(!canAdd).accessibilityLabel("Add Section").help("Append a new section")
        }
        .controlSize(.small).padding(.horizontal, 10).frame(width: headerWidth, height: 34)
        .background(Color(white: 0.18))
    }

    private func cell(_ section: SongSection, left: Double, width: Double, edgeVisible: Bool) -> some View {
        let active = section.id == selected
        let color = sectionColor(section)
        let grip = edgeVisible ? min(10, width / 3) : 0
        let shape = RoundedRectangle(cornerRadius: 4)
        return HStack(spacing: 4) {
            if width > 24 {
                Text(section.name).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength: 0)
                if width > 108 {
                    Text("\(section.length) bar\(section.length == 1 ? "" : "s")")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                }
            }
        }
        .padding(.leading, min(width / 2, 7)).padding(.trailing, grip)
        .frame(width: max(1, width - 1), height: 28, alignment: .leading)
        .foregroundStyle(.white)
        .background(color.opacity(active ? 0.84 : 0.54), in: shape)
        .overlay(shape.strokeBorder(active ? Color.white : color, lineWidth: active ? 1.5 : 1))
        .overlay(alignment: .trailing) {
            if grip >= 6 {
                Capsule().fill(.white.opacity(0.7)).frame(width: 2, height: 14)
                    .frame(width: grip).allowsHitTesting(false)
            }
        }
        .clipped().contentShape(Rectangle())
        .opacity(preview?.id == section.id ? 0.65 : 1)
        .gesture(gesture(section, left: left, edge: edgeVisible ? width - grip : .infinity))
        .contextMenu { actions(section) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(section.name)
        .accessibilityValue("Bars \(section.start + 1) through \(section.end)")
        .accessibilityAddTraits(active ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { select(section.id) }
        .accessibilityAction(named: "Cycle Section") { cycle(section.id) }
        .accessibilityAction(named: "Rename Section") { rename(section) }
        .accessibilityAdjustableAction { direction in
            let length = section.length + (direction == .increment ? 1 : -1)
            if (1...maximumLength(section)).contains(length) { edit(.resize(section.id, length)) }
        }
        .help("\(section.name) · Drag to move · ⌥ drag to copy · Drag right edge to resize · Double-click to rename · ⇧ click to cycle")
    }

    private func sectionColor(_ section: SongSection) -> Color {
        switch section.name.lowercased() {
        case "intro": .teal
        case "verse": .blue
        case "chorus": .orange
        case "bridge": .purple
        case "outro": .pink
        default: Color(hue: Double(section.id.uuid.0) / 256, saturation: 0.65, brightness: 0.8)
        }
    }

    private func maximumLength(_ section: SongSection) -> Int {
        let next = song.sections.first { $0.start == section.end }
        return (next.map { $0.end - 1 } ?? song.bars) - section.start
    }

    private func gesture(_ section: SongSection, left: Double, edge: Double) -> some Gesture {
        let drag = DragGesture(minimumDistance: 4)
            .updating($preview) { value, state, _ in
                state = target(section, drag: value, left: left, edge: edge)
            }
            .onEnded { value in
                if let action = target(section, drag: value, left: left, edge: edge).action { edit(action) }
            }
        let loop = TapGesture().modifiers(.shift).onEnded { cycle(section.id) }
        let double = TapGesture(count: 2).onEnded { rename(section) }
        let single = TapGesture().onEnded { select(section.id) }
        return drag.exclusively(before: loop.exclusively(before: double.exclusively(before: single)))
    }

    private func target(_ section: SongSection, drag: DragGesture.Value, left: Double, edge: Double) -> Preview {
        if drag.startLocation.x >= edge {
            let x = view.x(Double(section.end)) + drag.translation.width
            let bar = view.bar(at: x)
            let midpoint = (view.x(Double(bar)) + view.x(Double(bar + 1))) / 2
            let end = bar + (x >= midpoint ? 1 : 0)
            let length = min(maximumLength(section), max(1, end - section.start))
            return Preview(id: section.id, bar: section.start + length,
                           label: "\(length) bar\(length == 1 ? "" : "s")",
                           action: length == section.length ? nil : .resize(section.id, length))
        }

        // Use the original timeline boundaries. Removing the source and
        // shifting later sections is handled once by the edit operation.
        let pointer = left + drag.location.x
        var boundary = 0
        var distance = abs(pointer - view.x(0))
        for candidate in song.sections {
            let next = abs(pointer - view.x(Double(candidate.end)))
            if next < distance { distance = next; boundary = candidate.end }
        }
        let copy = NSEvent.modifierFlags.contains(.option)
        if copy && song.bars + section.length > 1024 {
            return Preview(id: section.id, bar: boundary, label: "Bar limit", action: nil)
        }
        let unchanged = !copy && (boundary == section.start || boundary == section.end)
        let label = unchanged ? "No change" : (copy ? "Copy" : "Move") + " · Bar \(boundary + 1)"
        return Preview(id: section.id, bar: boundary, label: label,
                       action: unchanged ? nil : .move(section.id, boundary, copy: copy))
    }

    private func indicator(_ state: Preview) -> some View {
        let x = max(0, min(view.width - 2, view.x(Double(state.bar))))
        return ZStack(alignment: .leading) {
            Rectangle().fill(.white).frame(width: 2).offset(x: x)
            Text(state.label).lineLimit(1).monospacedDigit()
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 4))
                .offset(x: max(0, min(view.width - 117, x + 5)))
        }
    }

    @ViewBuilder private func actions(_ section: SongSection) -> some View {
        Button("Select Section") { select(section.id) }
        Button("Cycle Section") { cycle(section.id) }
        Button("Rename Section…") { rename(section) }
        Button("Duplicate Section") { edit(.move(section.id, section.end, copy: true)) }
            .disabled(song.bars + section.length > 1024)
        if let previous = song.sections.first(where: { $0.end == section.start }) {
            Button("Move Left") { edit(.move(section.id, previous.start, copy: false)) }
        }
        if let next = song.sections.first(where: { $0.start == section.end }) {
            Button("Move Right") { edit(.move(section.id, next.end, copy: false)) }
        }
        Divider()
        Button("Shorten by One Bar") { edit(.resize(section.id, section.length - 1)) }
            .disabled(section.length <= 1)
        Button("Extend by One Bar") { edit(.resize(section.id, section.length + 1)) }
            .disabled(section.length >= maximumLength(section))
        Divider()
        Button("Remove Section Only") { edit(.remove(section.id)) }
        Button("Delete Section and Contents…", role: .destructive) { deleting = section }
            .disabled(section.length >= song.bars)
    }

    private func rename(_ section: SongSection) {
        name = section.name
        renaming = section
    }

    private func renameEditor(_ section: SongSection) -> some View {
        let trimmed = MIDIMarker.clean(name)
        return VStack(alignment: .leading, spacing: 14) {
            Text("Rename Section").font(.headline)
            TextField("Section name", text: $name).accessibilityLabel("Section Name")
            HStack {
                Spacer()
                Button("Cancel") { renaming = nil }.keyboardShortcut(.cancelAction)
                Button("Rename") {
                    renaming = nil
                    edit(.rename(section.id, trimmed))
                }.keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(20).frame(width: 320)
    }
}
