import SwiftUI

struct MIDIVelocityLane: View {
    @Binding var part: MIDITrack
    let selected: Set<UUID>
    let beatWidth: Double
    let scrollX: Double
    let beats: Int
    let playhead: Double
    let editing: (Bool) -> Void
    @State private var previous: VelocityPoint?
    @State private var onlySelected = false
    private let padding = 7.0
    private var scale: Double { beatWidth / Double(MIDIComposition.ticksPerBeat) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 5) {
                Text("VEL").font(.caption2.bold())
                Text(previous.map { String($0.velocity) } ?? "127")
                    .font(.system(.caption, design: .monospaced))
                Toggle(isOn: $onlySelected) {
                    Image(systemName: "rectangle.dashed")
                }
                .toggleStyle(.button)
                .controlSize(.mini)
                .help("Edit selected notes only")
                .accessibilityLabel("Velocity Selection Only")
            }
            .frame(width: 52)
            GeometryReader { proxy in
                Canvas { context, size in
                    draw(in: &context, size: size)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if previous == nil { editing(true) }
                        let h = max(1, proxy.size.height - 2 * padding)
                        let fraction = 1 - (value.location.y - padding) / h
                        let tick = Int(((value.location.x + scrollX) / scale).rounded())
                        let point = VelocityPoint(tick: tick, velocity: Int((127 * fraction).rounded()))
                        part.drawVelocity(from: previous ?? point, to: point,
                                          tolerance: Int(4 / scale), selection: onlySelected ? selected : nil)
                        previous = point
                    }
                    .onEnded { _ in finish() })
                .accessibilityLabel("Note Velocity")
                .accessibilityValue(part.notes.prefix(16).map { String($0.velocity) }.joined(separator: ", "))
                .help("Drag across note starts to draw velocity · Toggle selection only to isolate chord tones")
            }
        }
        .frame(height: 90)
        .background(Color(white: 0.09))
        .overlay(alignment: .top) { Divider() }
        .onDisappear { finish() }
    }

    private func finish() {
        guard previous != nil else { return }
        previous = nil
        editing(false)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let height = size.height - padding * 2
        let first = max(0, Int(scrollX / beatWidth))
        let last = min(beats, Int(ceil((scrollX + size.width) / beatWidth)))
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
        for note in part.notes {
            let x = Double(note.startTick) * scale - scrollX
            guard x >= -4, x <= size.width + 4 else { continue }
            let fraction = Double(note.velocity) / 127
            let y = padding + height * (1 - fraction)
            let highlighted = selected.contains(note.id)
            let color = Self.color(note.velocity).opacity(onlySelected && !highlighted ? 0.22 : 1)
            context.fill(Path(CGRect(x: x - 1, y: y, width: 3, height: fraction * height)), with: .color(color))
            let handle = Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 7, height: 7))
            context.fill(handle, with: .color(color))
            if highlighted { context.stroke(handle, with: .color(.white), lineWidth: 1.5) }
        }
        context.fill(Path(CGRect(x: playhead - scrollX, y: 0, width: 1, height: size.height)),
                     with: .color(.white))
    }

    static func color(_ velocity: Int) -> Color {
        Color(hue: 0.61 * (1 - Double(velocity) / 127), saturation: 0.75, brightness: 0.94)
    }
}
