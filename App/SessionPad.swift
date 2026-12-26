import SwiftUI

/// Both axes run from zero to one. The plot's coordinate system points down.
struct SessionPad: View {
    @Binding var intensity: Double
    @Binding var complexity: Double

    @FocusState private var focused: Bool
    @GestureState private var dragging = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    private let gold = Color(red: 1, green: 0.71, blue: 0.22)
    private let border = RoundedRectangle(cornerRadius: 7, style: .continuous)

    private func bounded(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0.5
    }

    private func update(_ axis: Binding<Double>, to value: Double) {
        let next = bounded(value)
        if next != axis.wrappedValue { axis.wrappedValue = next }
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let compact = size.width < 215 || size.height < 130
            let inset: CGFloat = compact ? 53 : 59
            let top: CGFloat = compact ? 23 : 27
            let plot = CGRect(x: inset, y: top, width: max(1, size.width - 2 * inset),
                              height: max(1, size.height - 2 * top))
            let point = CGPoint(x: plot.minX + plot.width * CGFloat(bounded(complexity)),
                                y: plot.maxY - plot.height * CGFloat(bounded(intensity)))
            ZStack {
                border.fill(LinearGradient(colors: [Color(white: 0.075), Color(white: 0.135)],
                                           startPoint: .top, endPoint: .bottom))
                grid(in: plot, point: point)
                VStack {
                    Text("Loud")
                    Spacer()
                    Text("Soft")
                }.padding(.vertical, 4)
                HStack {
                    Text("Simple")
                    Spacer()
                    Text("Complex")
                }.padding(.horizontal, 5)
                puck(diameter: compact ? 15 : 19).position(point)
                border.strokeBorder(focused ? gold : .white.opacity(0.16), lineWidth: focused ? 1.5 : 1)
            }
            .font(.system(size: compact ? 9 : 10, weight: .medium))
            .foregroundStyle(.white.opacity(contrast == .increased ? 1 : 0.77))
            .contentShape(border)
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { event in
                    focused = true
                    update($complexity, to: Double((event.location.x - plot.minX) / plot.width))
                    update($intensity, to: Double((plot.maxY - event.location.y) / plot.height))
                })
        }
        .frame(minWidth: 180, idealWidth: 220, maxWidth: 270,
               minHeight: 100, idealHeight: 140, maxHeight: 190)
        .opacity(enabled ? 1 : 0.45)
        .focusable()
        .focused($focused)
        .focusedValue(\.trackHeaderControlFocused, true)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return]) { key in
            guard key.modifiers.intersection([.control, .command, .option]).isEmpty else { return .ignored }
            let step = key.modifiers.contains(.shift) ? 0.01 : 0.05
            switch key.key {
            case .leftArrow: update($complexity, to: bounded(complexity) - step)
            case .rightArrow: update($complexity, to: bounded(complexity) + step)
            case .downArrow: update($intensity, to: bounded(intensity) - step)
            case .upArrow: update($intensity, to: bounded(intensity) + step)
            case .return:
                update($complexity, to: 0.5)
                update($intensity, to: 0.5)
            default: return .ignored
            }
            return .handled
        }
        .help("Drag horizontally for complexity and vertically for intensity. Use arrow keys, Shift for fine steps, or Return to center.")
        .accessibilityRepresentation {
            VStack {
                Slider(value: $intensity, in: 0...1, step: 0.01) { Text("Intensity") }
                    .accessibilityHint("Soft to loud")
                Slider(value: $complexity, in: 0...1, step: 0.01) { Text("Complexity") }
                    .accessibilityHint("Simple to complex")
            }
        }
    }

    private func grid(in plot: CGRect, point: CGPoint) -> some View {
        Canvas { context, _ in
            let alpha: Double = contrast == .increased ? 0.42 : 0.2
            var dots = Path()
            for x in 0...8 {
                for y in 0...6 {
                    let px = plot.minX + CGFloat(x) * plot.width / 8
                    let py = plot.minY + CGFloat(y) * plot.height / 6
                    dots.addEllipse(in: CGRect(x: px - 0.85, y: py - 0.85, width: 1.7, height: 1.7))
                }
            }
            context.fill(dots, with: .color(.white.opacity(alpha)))
            func cross(at p: CGPoint) -> Path {
                var lines = Path()
                lines.move(to: CGPoint(x: plot.minX, y: p.y))
                lines.addLine(to: CGPoint(x: plot.maxX, y: p.y))
                lines.move(to: CGPoint(x: p.x, y: plot.minY))
                lines.addLine(to: CGPoint(x: p.x, y: plot.maxY))
                return lines
            }
            context.stroke(cross(at: CGPoint(x: plot.midX, y: plot.midY)), with: .color(.white.opacity(alpha)), lineWidth: 0.7)
            context.stroke(cross(at: point), with: .color(gold.opacity(dragging ? 0.75 : 0.38)), lineWidth: 1)
        }
    }

    private func puck(diameter: CGFloat) -> some View {
        Circle()
            .fill(LinearGradient(colors: [Color(red: 1, green: 0.91, blue: 0.52), gold,
                                          Color(red: 0.9, green: 0.48, blue: 0.06)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(Circle().strokeBorder(.white.opacity(0.55), lineWidth: 0.8))
            .frame(width: diameter, height: diameter)
            .shadow(color: .black.opacity(0.85), radius: 2, y: 1)
            .background(Circle().fill(gold.opacity(dragging ? 0.28 : 0.12)).padding(dragging ? -6 : -3))
    }
}
