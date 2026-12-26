import SwiftUI

struct TrackPanKnob: View {
    @Binding var pan: Float
    let editing: (Bool) -> Void

    @FocusState private var focused: Bool
    @GestureState private var dragging = false
    @State private var origin: Float?

    private var value: Float { pan.isFinite ? min(1, max(-1, pan)) : 0 }
    private var label: String {
        let amount = Int((abs(value) * 100).rounded())
        return amount == 0 ? "Center" : "\(amount)% \(value < 0 ? "left" : "right")"
    }

    var body: some View {
        ZStack {
            Circle().fill(Color(white: 0.1))
            Circle().trim(from: 0, to: 0.75)
                .stroke(.black.opacity(0.88), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(135))
                .frame(width: 21, height: 21)
            Circle().fill(.green).frame(width: 2.5, height: 2.5).offset(y: -10.5)
            Circle()
                .fill(LinearGradient(colors: [Color(white: 0.44), Color(white: 0.21), Color(white: 0.15)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
                .frame(width: 17, height: 17)
                .shadow(color: .black.opacity(0.6), radius: 1, y: 1)
            Capsule().fill(.white).frame(width: 1.8, height: 6)
                .offset(y: -4.5)
                .rotationEffect(.degrees(Double(value) * 135))
        }
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
        .focusable()
        .focused($focused)
        .focusedValue(\.trackHeaderControlFocused, true)
        .focusEffectDisabled()
        .overlay(Circle().strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 1).allowsHitTesting(false))
        .gesture(DragGesture(minimumDistance: 2)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { event in
                if origin == nil {
                    focused = true
                    origin = value
                    editing(true)
                }
                let distance = event.translation.width - event.translation.height
                let next = (origin ?? value) + Float(distance) / 100
                let snapped: Float = abs(next) <= 0.03 ? 0 : min(1, max(-1, next))
                if pan != snapped { pan = snapped }
            }
            .onEnded { _ in finishDrag() })
        .onChange(of: dragging) { if !dragging { finishDrag() } }
        .onDisappear { finishDrag() }
        .onTapGesture(count: 2) {
            focused = true
            set(0)
        }
        .onTapGesture { focused = true }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return]) { key in
            guard key.modifiers.intersection([.control, .command, .option]).isEmpty else { return .ignored }
            if key.key == .return {
                set(0)
            } else {
                let step: Float = key.modifiers.contains(.shift) ? 0.01 : 0.05
                set(value + (key.key == .leftArrow || key.key == .downArrow ? -step : step))
            }
            return .handled
        }
        .help("Pan · \(label)\nDrag or use arrow keys · Shift for fine steps\nDouble-click or press Return to center")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pan")
        .accessibilityValue(label)
        .accessibilityAdjustableAction { direction in
            set(value + (direction == .increment ? 0.05 : -0.05))
        }
        .accessibilityAction(named: "Center") { set(0) }
    }

    private func finishDrag() {
        guard origin != nil else { return }
        origin = nil
        editing(false)
    }

    private func set(_ next: Float) {
        let bounded = (min(1, max(-1, next)) * 100).rounded() / 100
        guard origin == nil, pan != bounded else { return }
        editing(true)
        pan = bounded
        editing(false)
    }
}
