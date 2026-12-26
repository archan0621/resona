import SwiftUI

struct MIDIExpression: Equatable, Sendable {
    private var controllers = [MIDIControlPoint.Kind: Int]()

    subscript(kind: MIDIControlPoint.Kind) -> Int {
        get {
            switch kind {
            case .bend: bend
            case .modulation: modulation
            default: controllers[kind] ?? kind.neutral
            }
        }
        set {
            let amount = min(kind.range.upperBound, max(kind.range.lowerBound, newValue))
            switch kind {
            case .bend: bend = amount
            case .modulation: modulation = amount
            default: controllers[kind] = amount == kind.neutral ? nil : amount
            }
        }
    }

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
    private let blue = Color(red: 0.49, green: 0.78, blue: 1)
    private let lilac = Color(red: 0.83, green: 0.72, blue: 1)
    private let violet = Color(red: 0.35, green: 0.22, blue: 0.61)
    private let indigo = Color(red: 0.15, green: 0.06, blue: 0.28)

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 3) {
                heading("Pitch Bend", tint: blue, value: bend > 0 ? "+\(bend)" : "\(bend)")
                bendStrip
            }
            .frame(width: 145)
            Divider().frame(height: 32)
            VStack(spacing: 3) {
                heading("Modulation", tint: lilac, value: expression.modulation == 0 ? "Off" : "\(expression.modulation)")
                modulationStrip
            }
        }
        .frame(maxWidth: 480)
        .frame(height: 42)
        .onDisappear { expression.dragBend(nil) }
    }

    private func heading(_ title: String, tint: Color, value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(tint)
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
                HStack(spacing: 3) {
                    bendKey("1", direction: "arrow.down", active: bend < 0)
                    bendKey("2", direction: "arrow.up", active: bend > 0)
                }
                Capsule().fill(.white)
                    .frame(width: max(2, abs(displacement)), height: 2)
                    .offset(x: displacement / 2, y: 8)
            }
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

    private func bendKey(_ key: String, direction: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Text(key)
            Image(systemName: direction)
        }
        .font(.caption.bold())
        .foregroundStyle(active ? Color(red: 0.02, green: 0.12, blue: 0.26) : .white)
        .frame(maxWidth: .infinity).frame(height: 23)
        .background(keycap(active ? blue : Color(red: 0.10, green: 0.34, blue: 0.63), active: active))
    }

    private func keycap(_ color: Color, active: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(color.gradient)
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(.white.opacity(active ? 0.75 : 0.2), lineWidth: active ? 1 : 0.5)
            }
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
                            Text("Off").font(.system(size: 9, weight: .semibold))
                        } else {
                            Capsule()
                                .fill(selected ? indigo : lilac)
                                .frame(width: 5, height: CGFloat(3 + 2 * index))
                        }
                    }
                    .foregroundStyle(selected ? indigo : .white)
                    .frame(maxWidth: .infinity).frame(height: 23)
                    .background(keycap(selected ? lilac : violet, active: selected))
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
