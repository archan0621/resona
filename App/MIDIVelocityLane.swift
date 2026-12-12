import SwiftUI

struct MIDIVelocityLane: View {
    @Binding var song: MIDIComposition
    let scope: RollScope
    let selected: Set<UUID>
    let beatWidth: Double
    let scrollX: Double
    let playhead: Double
    let trackColor: (Int) -> Color
    let editing: (Bool) -> Void
    @State private var stroke: MIDIVelocityEdit?
    @State private var firstPoint: VelocityPoint?
    @State private var previous: VelocityPoint?
    @State private var onlySelected = false
    @State private var ramp = false
    private let padding = 7.0
    private var scale: Double { beatWidth / Double(MIDIComposition.ticksPerBeat) }

    var body: some View {
        let layers = scope.layers(in: song)
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                Text("VEL").font(.caption2.bold())
                Text(previous.map { String($0.velocity) } ?? "127")
                    .font(.system(.caption, design: .monospaced))
                Toggle(isOn: $onlySelected) { Image(systemName: "rectangle.dashed") }
                    .help("Edit selected notes only")
                    .accessibilityLabel("Velocity Selection Only")
                Toggle(isOn: $ramp) { Image(systemName: "line.diagonal") }
                    .help("Draw a straight velocity ramp")
                    .accessibilityLabel("Velocity Ramp")
            }
            .toggleStyle(.button)
            .controlSize(.mini)
            .frame(width: 52)
            GeometryReader { proxy in
                Canvas { context, size in
                    draw(layers, in: &context, size: size)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let h = max(1, proxy.size.height - 2 * padding)
                        let fraction = 1 - (value.location.y - padding) / h
                        let tick = Int(((value.location.x + scrollX) / scale).rounded())
                        let point = VelocityPoint(tick: tick, velocity: Int((127 * fraction).rounded()))
                        if stroke == nil {
                            guard let edit = MIDIVelocityEdit(song, scope: scope, selection: onlySelected ? selected : nil) else { return }
                            editing(true)
                            stroke = edit
                            firstPoint = point
                        }
                        let start = ramp ? firstPoint : previous
                        stroke?.draw(&song, from: start ?? point, to: point, tolerance: Int(4 / scale), ramp: ramp)
                        previous = point
                    }
                    .onEnded { _ in finish() })
                .accessibilityLabel("Note Velocity")
                .accessibilityValue(layers.map { layer in
                    let values = layer.notes.prefix(16).map { String($0.velocity) }.joined(separator: ", ")
                    return scope == .track ? values : "\(song.tracks[layer.index].title) \(values)"
                }.joined(separator: " · "))
                .help("Drag across note starts to draw velocity · Use selection only to isolate individual chord tones")
                .overlay {
                    if onlySelected && selected.isEmpty {
                        Text("Select notes to edit velocity").font(.caption).foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(height: 90)
        .background(Color(white: 0.09))
        .overlay(alignment: .top) { Divider() }
        .onDisappear { finish() }
    }

    private func finish() {
        guard stroke != nil else { return }
        previous = nil
        firstPoint = nil
        stroke = nil
        editing(false)
    }

    private func draw(_ layers: [RollScope.Layer], in context: inout GraphicsContext, size: CGSize) {
        let height = size.height - padding * 2
        let first = max(0, Int(scrollX / beatWidth))
        let last = min(song.bars * 4, Int(ceil((scrollX + size.width) / beatWidth)))
        if last >= first {
            for beat in first...last {
                let x = Double(beat) * beatWidth - scrollX
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                             with: .color(.white.opacity(beat.isMultiple(of: 4) ? 0.28 : 0.1)))
            }
        }
        for fraction in [0.0, 0.5, 1.0] {
            context.fill(Path(CGRect(x: 0, y: padding + fraction * height, width: size.width, height: 1)),
                         with: .color(.white.opacity(0.12)))
        }
        for layer in layers {
            let tint = trackColor(layer.index)
            for note in layer.notes {
                let x = Double(note.startTick) * scale - scrollX
                guard x >= -4, x <= size.width + 4 else { continue }
                let fraction = Double(note.velocity) / 127
                let y = padding + height * (1 - fraction)
                let highlighted = selected.contains(note.id)
                let alpha = onlySelected && !highlighted ? 0.18 : 1.0
                let stem = (scope == .track ? Self.color(note.velocity) : tint).opacity(alpha)
                context.fill(Path(CGRect(x: x - 1, y: y, width: 3, height: fraction * height)), with: .color(stem))
                let handle = Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7))
                context.fill(handle, with: .color(Self.color(note.velocity).opacity(alpha)))
                context.stroke(handle, with: .color(highlighted ? .white : stem), lineWidth: highlighted ? 1.5 : 1)
            }
        }
        if ramp, let firstPoint, let previous {
            var line = Path()
            for point in [firstPoint, previous] {
                let location = CGPoint(x: Double(point.tick) * scale - scrollX,
                                       y: padding + height * (1 - Double(point.velocity) / 127))
                if line.isEmpty { line.move(to: location) } else { line.addLine(to: location) }
            }
            context.stroke(line, with: .color(.white), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
        }
        context.fill(Path(CGRect(x: playhead - scrollX, y: 0, width: 1, height: size.height)),
                     with: .color(.white))
    }

    static func color(_ velocity: Int) -> Color {
        Color(hue: 0.61 * (1 - Double(velocity) / 127), saturation: 0.75, brightness: 0.94)
    }
}
