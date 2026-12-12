import SwiftUI

struct MIDIStepRhythm: Equatable {
    enum Division: Equatable { case straight, dotted, triplet }
    enum Gate: Int, CaseIterable {
        case staccato = 50, detached = 75, normal = 90, legato = 100

        var title: String {
            switch self {
            case .staccato: "Staccato"
            case .detached: "Detached"
            case .normal: "Normal"
            case .legato: "Legato"
            }
        }

        func duration(for advance: Int) -> Int { max(1, (advance * rawValue + 50) / 100) }
    }

    static let bases = [1920, 960, 480, 240, 120, 60, 30]
    var base = 480 { didSet { if oldValue != base { tripletIndex = 0 } } }
    var division = Division.straight { didSet { tripletIndex = 0 } }
    var gate = Gate.legato
    private(set) var tripletIndex = 0

    var advance: Int {
        switch division {
        case .straight: base
        case .dotted: base * 3 / 2
        case .triplet: base * 2 / 3
        }
    }

    var duration: Int { gate.duration(for: advance) }

    mutating func didAdvance() {
        guard division == .triplet else { return }
        tripletIndex += 1
        if tripletIndex == 3 { division = .straight }
    }

    static func isGatedStep(advance: Int, duration: Int) -> Bool {
        guard duration < advance,
              bases.contains(where: { $0 == advance || $0 * 3 / 2 == advance || $0 * 2 / 3 == advance }) else { return false }
        return Gate.allCases.contains { $0.duration(for: advance) == duration }
    }
}

struct MIDIStepRhythmControls: View {
    @Binding var rhythm: MIDIStepRhythm

    var body: some View {
        HStack(spacing: 4) {
            Picker("Step Length", selection: $rhythm.base) {
                ForEach(MIDIStepRhythm.bases, id: \.self) { ticks in
                    Text(ticks == 1920 ? "1 Bar" : "1/\(1920 / ticks)").tag(ticks)
                }
            }
            .labelsHidden().frame(width: 62)
            .help("Advance \(rhythm.advance) ticks · Hold for \(rhythm.duration) ticks")
            Toggle("•", isOn: toggled(.dotted))
                .accessibilityLabel("Dotted Step")
                .help("Add half of the current note value")
            Toggle("3", isOn: toggled(.triplet))
                .accessibilityLabel("Triplet Group")
                .accessibilityValue(rhythm.division == .triplet ? "\(3 - rhythm.tripletIndex) remaining" : "Off")
                .help("Enter three steps in the time of two")
            Menu {
                Picker("Step Gate", selection: $rhythm.gate) {
                    ForEach(MIDIStepRhythm.Gate.allCases, id: \.self) { gate in
                        Text("\(gate.title) · \(gate.rawValue)%").tag(gate)
                    }
                }.pickerStyle(.inline)
            } label: {
                Text("Gate \(rhythm.gate.rawValue)%").monospacedDigit()
            }
            .frame(width: 86)
            .accessibilityLabel("Step Gate")
            .accessibilityValue(rhythm.gate.title)
            .help("Control sounding time without changing the distance between attacks")
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .font(.caption)
        .frame(width: 220, height: 26)
    }

    private func toggled(_ value: MIDIStepRhythm.Division) -> Binding<Bool> {
        Binding(get: { rhythm.division == value }, set: { rhythm.division = $0 ? value : .straight })
    }
}
