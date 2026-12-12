import SwiftUI

struct QuantizeSettings {
    var pitches = ScaleQuantizer()
    var guide = false
    var snapNew = false
    var division = 0
    var strength = 100
    var swing = 50

    func timing(snap: Int) -> TimeQuantizer {
        TimeQuantizer(step: division == 0 ? snap : division, strength: strength, swing: swing)
    }
}

struct QuantizeInspector: View {
    @Binding var settings: QuantizeSettings
    let snap: Int
    let canEdit: Bool
    let pitched: Bool
    let apply: (NoteCorrection) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(spacing: 5) {
                    Picker("Grid", selection: $settings.division) {
                        Text("Use Snap").tag(0)
                        Text("1/1").tag(1920)
                        Text("1/2").tag(960)
                        NoteDivisions()
                    }
                    adjustment("Strength", value: $settings.strength, range: 0...100)
                    adjustment("Swing", value: $settings.swing, range: 50...75)
                    HStack {
                        Button("Apply Timing") { apply(.time(settings.timing(snap: snap))) }
                        reset("Restore Original Timing", correction: .time(nil))
                    }
                    .disabled(!canEdit)
                }
                .padding(.top, 6)
            } label: {
                Text("Time Quantize").bold()
            }
            Divider()
            HStack {
                Text("Scale Quantize").bold()
                Spacer()
                Toggle(isOn: $settings.guide) {
                    Image(systemName: "eye").accessibilityLabel("Show Scale")
                }
                .toggleStyle(.button)
                .help("Highlight scale tones and roots on the piano roll")
            }
            HStack(spacing: 4) {
                Picker("Root", selection: $settings.pitches.root) {
                    ForEach(0..<12, id: \.self) { Text(ScaleQuantizer.roots[$0]).tag($0) }
                }.labelsHidden().frame(width: 46)
                Picker("Scale", selection: $settings.pitches.scale) {
                    ForEach(PitchScale.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().lineLimit(1)
            }
            HStack(spacing: 4) {
                Button("Apply Scale") { apply(.pitch(settings.pitches)) }
                    .disabled(!canEdit || !pitched)
                reset("Restore Original Pitch", correction: .pitch(nil))
                    .disabled(!canEdit || !pitched)
                Spacer(minLength: 0)
                Button { settings.pitches.preferUp.toggle() } label: {
                    Image(systemName: settings.pitches.preferUp ? "arrow.up" : "arrow.down")
                }
                .accessibilityLabel("Equal Distance")
                .accessibilityValue(settings.pitches.preferUp ? "Prefer higher" : "Prefer lower")
                .help("When two scale tones are equally close, prefer the higher or lower one")
            }
            Toggle("Snap New Notes", isOn: $settings.snapNew)
                .disabled(!pitched)
                .help("Snap notes drawn with the pencil to this scale")
        }
        .font(.caption).controlSize(.small)
    }

    private func reset(_ label: String, correction: NoteCorrection) -> some View {
        Button { apply(correction) } label: { Image(systemName: "arrow.uturn.backward") }
            .accessibilityLabel(label).help(label)
    }

    private func adjustment(_ title: String, value: Binding<Int>, range: ClosedRange<Double>) -> some View {
        VStack(spacing: 1) {
            LabeledContent(title, value: "\(value.wrappedValue)%").monospacedDigit()
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                   in: range, step: 1)
                .accessibilityLabel(title)
        }
    }
}

struct NoteDivisions: View {
    var body: some View {
        Text("1/4").tag(480)
        Text("1/8").tag(240)
        Text("1/16").tag(120)
        Text("1/32").tag(60)
        Text("1/64").tag(30)
        Text("1/4T").tag(320)
        Text("1/8T").tag(160)
        Text("1/16T").tag(80)
    }
}
