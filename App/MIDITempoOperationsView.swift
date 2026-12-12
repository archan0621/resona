import SwiftUI

struct TempoSelection: Identifiable {
    let id = UUID()
    let song: MIDIComposition
    let ticks: Range<Int>
    let title: String
}

struct MIDITempoOperationsView: View {
    private enum Mode: String, CaseIterable {
        case ramp = "Tempo Curve"
        case constant = "Constant"
        case average = "Average"
        case scale = "Scale"
    }

    let input: TempoSelection
    let apply: (MIDIComposition) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode = Mode.ramp
    @State private var start: String
    @State private var end: String
    @State private var percent = "110"
    @State private var curve = MIDITempoCurve()
    @State private var hold = false
    @State private var preview: MIDIComposition?
    @State private var rendered: MIDITempoOperation?

    init(input: TempoSelection, apply: @escaping (MIDIComposition) -> Void) {
        self.input = input
        self.apply = apply
        let first = input.song.tempoMap.bpm(at: input.ticks.lowerBound)
        let last = input.song.tempoMap.bpm(at: input.ticks.upperBound - 1)
        _start = State(initialValue: String(first))
        _end = State(initialValue: String(first == last ? (first > 979 ? first - 20 : first + 20) : last))
    }

    private var operation: MIDITempoOperation? {
        switch mode {
        case .ramp:
            guard let a = Int(start), let b = Int(end) else { return nil }
            return .ramp(start: a, end: b, curve: curve, continueTempo: hold)
        case .constant:
            guard let bpm = Int(start) else { return nil }
            return .constant(bpm)
        case .average: return .average
        case .scale:
            guard let amount = Int(percent) else { return nil }
            return .scale(percent: amount)
        }
    }

    private var continues: Bool { mode == .ramp && hold && input.ticks.upperBound < input.song.endTick }

    private func refresh(_ request: MIDITempoOperation?) async {
        guard let request else {
            preview = nil
            rendered = nil
            return
        }
        // Coalesce rapid slider changes before expanding long, high-resolution curves.
        try? await Task.sleep(for: .milliseconds(45))
        guard !Task.isCancelled else { return }
        let range = input.ticks
        let result = await Task.detached(priority: .userInitiated) { [song = input.song] () -> MIDIComposition? in
            var candidate = song
            return candidate.applyTempo(request, in: range) ? candidate : nil
        }.value
        guard !Task.isCancelled else { return }
        preview = result
        rendered = request
    }

    var body: some View {
        let request = operation
        let pending = rendered != request
        let result = pending ? nil : preview
        let meter = input.song.meter
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Tempo Operations", systemImage: "metronome").font(.headline)
                Spacer()
                Text("\(input.title)   \(meter.position(input.ticks.lowerBound)) – \(meter.position(input.ticks.upperBound))")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            Picker("Operation", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
            }.pickerStyle(.segmented).labelsHidden()
            chart(preview?.tempoMap)
            settings
            Divider()
            HStack {
                if pending {
                    Text("Updating preview…").foregroundStyle(.secondary)
                } else if let result {
                    Text("\(duration(input.song)) s  →  \(duration(result)) s")
                        .monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text("Check the range, tempo (4–999 BPM), and project length.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard let result else { return }
                    apply(result)
                    dismiss()
                }
                .disabled(result == nil || result?.tempoEvents == input.song.tempoEvents && result?.bpm == input.song.bpm)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 510)
        .task(id: request) { await refresh(request) }
    }

    private func duration(_ song: MIDIComposition) -> String {
        let range = input.ticks
        let seconds = song.tempoMap.seconds(at: Double(range.upperBound)) - song.tempoMap.seconds(at: Double(range.lowerBound))
        return String(format: "%.3f", seconds)
    }

    @ViewBuilder private var settings: some View {
        switch mode {
        case .ramp:
            HStack {
                field("Start", text: $start, unit: "BPM")
                Spacer()
                field("End", text: $end, unit: "BPM")
                Spacer()
                Picker("Snap", selection: $curve.division) {
                    ForEach(MIDITempoCurve.divisions, id: \.self) { Text("1/\($0)").tag($0) }
                }.frame(width: 120)
            }
            HStack {
                Text("Late").foregroundStyle(.secondary)
                Slider(value: $curve.bend, in: -1...1, step: 0.01).accessibilityLabel("Curvature")
                Text("Early").foregroundStyle(.secondary)
                Button("Linear") { curve.bend = 0 }.disabled(abs(curve.bend) < 0.0001)
            }
            if MIDIComposition.ticksPerBar / curve.division >= input.ticks.count - (continues ? 0 : 1) {
                Text("Choose a finer snap to hear intermediate tempos in this range.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if input.ticks.upperBound < input.song.endTick {
                Toggle("Continue with end tempo until the next point", isOn: $hold)
            }
        case .constant:
            field("Tempo", text: $start, unit: "BPM")
        case .average:
            Text("Replace tempo changes with one tempo that preserves the section’s duration.")
                .foregroundStyle(.secondary)
        case .scale:
            field("Scale all tempos by", text: $percent, unit: "%")
        }
    }

    private func field(_ label: String, text: Binding<String>, unit: String) -> some View {
        HStack(spacing: 5) {
            Text(label)
            TextField(label, text: text).frame(width: 52).multilineTextAlignment(.trailing)
                .labelsHidden().monospacedDigit()
            Text(unit).foregroundStyle(.secondary)
        }
    }

    // Sample by screen column, so even a long project has a bounded preview cost.
    private func chart(_ edited: MIDITempoMap?) -> some View {
        let ticks = input.ticks
        let original = input.song.tempoMap
        let includeBoundary = continues
        return Canvas { context, size in
            let count = Int(size.width)
            guard count > 0 else { return }
            let edge = includeBoundary ? count * 9 / 10 : count
            func samples(_ map: MIDITempoMap) -> [Double] {
                (0...count).map { i in
                    let span = includeBoundary ? ticks.count : ticks.count - 1
                    let tick = ticks.lowerBound + span * min(i, edge) / max(1, edge)
                    return 60_000_000 / Double(map.microseconds(at: tick))
                }
            }
            let before = samples(original)
            let after = edited.map(samples) ?? []
            let all = before + after
            let low = (all.min() ?? 0) - 5
            let high = (all.max() ?? 0) + 5
            func line(_ values: [Double]) -> Path {
                var path = Path()
                for (i, rate) in values.enumerated() {
                    let y = 18 + (size.height - 36) * (high - rate) / (high - low)
                    let point = CGPoint(x: Double(i), y: y)
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                return path
            }
            if includeBoundary {
                let area = CGRect(x: CGFloat(edge), y: 18, width: size.width - CGFloat(edge), height: size.height - 18)
                context.fill(Path(area), with: .color(.cyan.opacity(0.12)))
            }
            context.stroke(line(before), with: .color(.gray), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            context.stroke(line(after), with: .color(.cyan), lineWidth: 2)
            for index in [0, count] where !after.isEmpty {
                let value = String(format: "%.2f BPM", after[index])
                let text = Text(value).font(.caption.monospacedDigit()).foregroundColor(.cyan)
                context.draw(text, at: CGPoint(x: index == 0 ? 8 : size.width - 8, y: 11),
                             anchor: index == 0 ? .leading : .trailing)
            }
        }
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 6))
        .frame(height: 126)
        .accessibilityLabel("Tempo preview")
    }
}
