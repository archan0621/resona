import SwiftUI

struct MIDIExpression: Equatable, Sendable {
    private var wheel = 0
    private var held = [UInt16]()
    private var pointer: Int?
    var modulation: Int {
        didSet { modulation = min(127, max(0, modulation)) }
    }

    // The physical key codes for digits 3 through 8 are not consecutive.
    static let modulationKeys: [UInt16] = [20, 21, 23, 22, 26, 28]
    static let amounts = [0, 25, 51, 76, 102, 127]

    init(bend: Int = 0, modulation: Int = 0) {
        wheel = max(-8192, min(8191, bend))
        self.modulation = max(0, min(127, modulation))
    }

    var bend: Int {
        get {
            if let pointer { return pointer }
            guard let key = held.last else { return wheel }
            return key == 18 ? -8192 : 8191
        }
        set { wheel = max(-8192, min(8191, newValue)) }
    }

    var pitchBendValue: UInt16 { UInt16(bend + 8192) }

    @discardableResult
    mutating func handle(keyCode: UInt16, down: Bool) -> Bool {
        if keyCode == 18 || keyCode == 19 {
            if down {
                if !held.contains(keyCode) { held.append(keyCode) }
            } else {
                held.removeAll { $0 == keyCode }
            }
            return true
        }
        guard let index = Self.modulationKeys.firstIndex(of: keyCode) else { return false }
        if down { modulation = Self.amounts[index] }
        return true
    }

    mutating func dragBend(_ amount: Double?) {
        guard let amount else { pointer = nil; return }
        let value = max(-1, min(1, amount))
        pointer = Int((value * (value < 0 ? 8192 : 8191)).rounded())
    }
}

struct MIDIExpressionControls: View {
    @Binding var expression: MIDIExpression
    private var bend: Int { expression.bend }

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 3) {
                heading("Pitch Bend", value: bend > 0 ? "+\(bend)" : "\(bend)")
                bendStrip
            }
            .frame(width: 145)
            Divider().frame(height: 32)
            VStack(spacing: 3) {
                heading("Modulation", value: expression.modulation == 0 ? "Off" : "\(expression.modulation)")
                modulationStrip
            }
        }
        .frame(maxWidth: 480)
        .frame(height: 42)
        .onDisappear { expression.dragBend(nil) }
    }

    private func heading(_ title: String, value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.cyan)
        }
        .font(.system(size: 10, weight: .semibold))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private var bendStrip: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let displacement = CGFloat(bend) / 8192 * (width / 2 - 2)
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.32))
                Rectangle().fill(.cyan.opacity(0.30))
                    .frame(width: abs(displacement)).offset(x: displacement / 2)
                Capsule().fill(bend == 0 ? Color.secondary : .cyan)
                    .frame(width: 3, height: 18).offset(x: displacement)
                HStack(spacing: 5) {
                    Text("1")
                    Image(systemName: "arrow.down")
                    Spacer()
                    Image(systemName: "arrow.up")
                    Text("2")
                }
                .padding(.horizontal, 10)
                .font(.caption.bold())
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.14)) }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    expression.dragBend(Double(2 * value.location.x / max(1, width) - 1))
                }
                .onEnded { _ in expression.dragBend(nil) })
        }
        .frame(height: 23)
        .help("Drag left or right, or hold 1 or 2. Release to return.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pitch Bend Wheel")
        .accessibilityValue("\(bend)")
        .accessibilityAdjustableAction { direction in
            expression.bend = (bend / 1024 + (direction == .increment ? 1 : -1)) * 1024
        }
        .accessibilityAction(named: "Center") { expression.bend = 0 }
    }

    private var modulationStrip: some View {
        HStack(spacing: 3) {
            ForEach(MIDIExpression.amounts.indices, id: \.self) { index in
                let amount = MIDIExpression.amounts[index]
                let selected = expression.modulation == amount
                Button {
                    expression.modulation = amount
                } label: {
                    HStack(spacing: 5) {
                        Text("\(index + 3)").font(.caption.bold())
                        if index == 0 {
                            Text("Off").font(.system(size: 9))
                        } else {
                            Capsule()
                                .fill(selected ? Color.black.opacity(0.7) : .secondary)
                                .frame(width: 5, height: CGFloat(3 + 2 * index))
                        }
                    }
                    .foregroundStyle(selected ? Color.black : .primary)
                    .frame(maxWidth: .infinity).frame(height: 23)
                    .background(selected ? Color.cyan : Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Modulation \(index + 3)")
                .accessibilityValue(selected ? "Selected, \(amount)" : "\(amount)")
                .help("Key \(index + 3) · Modulation \(amount)")
            }
        }
    }
}
