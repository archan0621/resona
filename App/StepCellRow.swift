import SwiftUI

struct StepCellRow: View {
    let velocities: [Int?]
    let activeStep: Int?
    let color: Color
    let velocityMode: Bool
    let pitchName: String
    let change: (Int, Int?) -> Void
    let editing: (Bool) -> Void

    private struct Stroke {
        let erase: Bool
        var index: Int
        var velocity: Int?
    }

    @State private var stroke: Stroke?
    @GestureState private var dragging = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width / CGFloat(max(1, velocities.count))
            HStack(spacing: 0) {
                ForEach(velocities.indices, id: \.self) { index in
                    cell(index, width: width)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { draw($0, width: width) }
                .onEnded { event in
                    draw(event, width: width)
                    if velocityMode, let stroke, stroke.velocity == nil {
                        change(stroke.index, stroke.erase ? nil : 96)
                    }
                    finish()
                })
        }
        .frame(height: 40)
        .onChange(of: dragging) { if !dragging { finish() } }
        .onChange(of: velocities.count) { finish() }
        .onChange(of: velocityMode) { finish() }
        .onDisappear { finish() }
    }

    private func cell(_ index: Int, width: CGFloat) -> some View {
        let velocity = velocities[index]
        let level = CGFloat(velocity ?? 0) / 127
        let current = activeStep == index
        let shape = RoundedRectangle(cornerRadius: min(width / 5, 5), style: .continuous)
        let value = velocity.map { "Velocity \($0)" } ?? "Off"
        return ZStack(alignment: .bottom) {
            shape.fill(Color(white: 0.105))
            shape.fill(color.opacity(index / 4 % 2 == 0 ? 0.17 : 0.09))
            if let velocity {
                shape.fill(color.opacity(velocityMode ? 0.18 : 0.55 + 0.38 * level))
                if velocityMode {
                    Rectangle().fill(color.gradient)
                        .frame(height: max(3, 36 * level))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .clipShape(shape)
                    if width >= 23 {
                        Text("\(velocity)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .shadow(color: .black, radius: 1, y: 1)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    Capsule().fill(.black.opacity(0.45))
                        .frame(width: max(1, (width - 10) * level), height: 2)
                        .padding(.bottom, 5)
                }
            }
            if current { shape.fill(.white.opacity(0.13)) }
            shape.strokeBorder(current ? Color.white : color.opacity(velocity == nil ? 0.24 : 0.85),
                               lineWidth: current ? 1.6 : 0.7)
        }
        .padding(.vertical, 2)
        .padding(.horizontal, min(width / 8, 1.5))
        .frame(width: width, height: 40)
        .contentShape(Rectangle())
        .help("\(pitchName) · Step \(index + 1) · \(value)\n" +
              (velocityMode ? "Click to toggle · Drag vertically to set velocity" : "Click to toggle · Drag to paint or erase"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(pitchName), step \(index + 1)")
        .accessibilityValue(current ? "\(value), playhead" : value)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { apply(index, velocity == nil ? 96 : nil) }
        .accessibilityAdjustableAction { direction in
            let next = (velocity ?? 0) + (direction == .increment ? 1 : -1)
            apply(index, next < 1 ? nil : min(127, next))
        }
    }

    private func apply(_ index: Int, _ value: Int?) {
        guard velocities.indices.contains(index), velocities[index] != value else { return }
        editing(true)
        change(index, value)
        editing(false)
    }

    private func draw(_ event: DragGesture.Value, width: CGFloat) {
        guard !velocities.isEmpty, width > 0 else { return }
        let last = velocities.count - 1
        let index = min(last, max(0, Int(event.location.x / width)))
        if stroke == nil {
            let start = min(last, max(0, Int(event.startLocation.x / width)))
            let erase = velocities[start] != nil
            stroke = Stroke(erase: erase, index: start)
            editing(true)
            if !velocityMode { change(start, erase ? nil : 96) }
        }
        guard var path = stroke, velocities.indices.contains(path.index) else { return }
        let distance = abs(index - path.index)
        let direction = index >= path.index ? 1 : -1
        if velocityMode {
            // Leave a stationary click as a toggle. Interpolate skipped steps during a fast sweep.
            guard path.velocity != nil || distance > 0 || abs(event.translation.height) >= 2 else { return }
            let start = path.velocity ?? velocity(at: event.startLocation.y)
            let end = velocity(at: event.location.y)
            if distance == 0 {
                if path.velocity != end { change(index, end) }
            } else {
                if path.velocity == nil { change(path.index, start) }
                for step in 1...distance {
                    let progress = Double(step) / Double(distance)
                    change(path.index + direction * step, start + Int((Double(end - start) * progress).rounded()))
                }
            }
            path.velocity = end
        } else {
            guard distance > 0 else { return }
            for step in 1...distance {
                let target = path.index + direction * step
                if (velocities[target] != nil) == path.erase { change(target, path.erase ? nil : 96) }
            }
        }
        path.index = index
        stroke = path
    }

    private func velocity(at y: CGFloat) -> Int {
        min(127, max(1, 1 + Int(((38 - y) / 36 * 126).rounded())))
    }

    private func finish() {
        guard stroke != nil else { return }
        stroke = nil
        editing(false)
    }
}
