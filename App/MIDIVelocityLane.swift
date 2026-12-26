import SwiftUI

/// Zoom is measured in points per quarter note, while grid lines follow the meter.
struct MIDIRollGrid {
    private let meter: MIDIMeter
    private let pointsPerTick: Double
    let beatCount: Int
    let width: Double
    var beatsPerBar: Int { meter.numerator }
    var beatWidth: Double { Double(meter.beatTicks) * pointsPerTick }

    init(song: MIDIComposition, beatWidth: Double) {
        meter = song.meter
        let end = song.endTick
        beatCount = meter.beat(at: end)
        let scale = beatWidth / Double(MIDIComposition.ticksPerBeat)
        pointsPerTick = scale > 0 && (scale * Double(end)).isFinite ? scale : 0
        width = Double(end) * pointsPerTick
    }

    func x(at beat: Int) -> Double { Double(meter.tick(atBeat: beat)) * pointsPerTick }
    func bar(at beat: Int) -> Int { meter.bar(at: meter.tick(atBeat: beat)) }
    func isBar(_ beat: Int) -> Bool { meter.tick(atBar: bar(at: beat)) == meter.tick(atBeat: beat) }
    func barWidth(at beat: Int) -> Double { Double(meter.range(ofBar: bar(at: beat)).count) * pointsPerTick }

    /// Keep the partial beat on the left for ruler labels, and the closing bar line.
    func visibleBeats(scrollX: Double, width: Double) -> Range<Int> {
        guard pointsPerTick > 0, width > 0, width.isFinite, scrollX.isFinite,
              scrollX <= self.width, scrollX + width >= 0 else { return 0..<0 }
        func index(_ x: Double) -> Int {
            if x >= self.width { return beatCount }
            return meter.beat(at: Int(floor(max(0, x) / pointsPerTick + 1e-8)))
        }
        return index(scrollX)..<(index(scrollX + width) + 1)
    }

    fileprivate func drawLines(in context: inout GraphicsContext, size: CGSize, scrollX: Double) {
        for beat in visibleBeats(scrollX: scrollX, width: size.width) {
            let x = self.x(at: beat) - scrollX
            context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                         with: .color(.white.opacity(isBar(beat) ? 0.28 : 0.1)))
        }
    }
}

struct MIDIVelocityLane: View {
    @Binding var song: MIDIComposition
    @Binding var parameter: MIDILaneParameter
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
                MIDILaneMenu(parameter: $parameter)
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
        MIDIRollGrid(song: song, beatWidth: beatWidth).drawLines(in: &context, size: size, scrollX: scrollX)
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
                let muted = song.tracks[layer.index].isSilenced(note)
                let velocityColor = muted ? Color.gray : Self.color(note.velocity)
                let stem = (scope == .track || muted ? velocityColor : tint).opacity(alpha)
                context.fill(Path(CGRect(x: x - 1, y: y, width: 3, height: fraction * height)), with: .color(stem))
                let handle = Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7))
                context.fill(handle, with: .color(velocityColor.opacity(alpha)))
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

enum MIDILaneParameter: String, CaseIterable {
    case velocity = "Note Velocity"
    case bend = "Pitch Bend"
    case modulation = "Modulation · CC1"
    case volume = "Volume · CC7"
    case pan = "Pan · CC10"
    case expression = "Expression · CC11"
    case sustain = "Sustain · CC64"

    var shortName: String {
        switch self {
        case .velocity: "Vel"
        case .bend: "PB"
        case .modulation: "CC1"
        case .volume: "CC7"
        case .pan: "CC10"
        case .expression: "CC11"
        case .sustain: "CC64"
        }
    }

    var controller: MIDIControlPoint.Kind? {
        switch self {
        case .velocity: nil
        case .bend: .bend
        case .modulation: .modulation
        case .volume: .volume
        case .pan: .pan
        case .expression: .expression
        case .sustain: .sustain
        }
    }
}

struct MIDILaneMenu: View {
    @Binding var parameter: MIDILaneParameter
    var body: some View {
        Menu {
            Picker("MIDI Parameter", selection: $parameter) {
                ForEach(MIDILaneParameter.allCases, id: \.self) { lane in
                    Text(lane.rawValue).tag(lane)
                }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 2) {
                Text(parameter.shortName).font(.caption2.bold())
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .frame(width: 44, height: 17)
            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("MIDI Parameter").accessibilityValue(parameter.rawValue)
        .help("Choose note velocity, pitch bend or a MIDI controller")
    }
}

struct MIDIControllerLane: View {
    @Binding var song: MIDIComposition
    @Binding var parameter: MIDILaneParameter
    let kind: MIDIControlPoint.Kind
    let beatWidth: Double
    let scrollX: Double
    let playhead: Double
    let recording: [MIDIControlPoint]
    let editing: (Bool) -> Void
    var selection: Range<Int>? = nil
    var grid = MIDIComposition.gridTicks
    @State private var curve = MIDIControlStroke.Curve.linear
    @State private var snapRamp = false
    @State private var showsRamp = false
    @State private var startFraction = 0.0
    @State private var endFraction = 1.0
    @State private var mode = MIDIControlStroke.Mode.pencil
    @State private var stroke: MIDIControlStroke?
    @State private var readout: Int?
    private var scale: Double { beatWidth / Double(MIDIComposition.ticksPerBeat) }
    private var tint: Color { kind == .bend ? Color(red: 0.31, green: 0.71, blue: 1) : Color(red: 0.75, green: 0.54, blue: 1) }
    private let inset = 7.0

    var body: some View {
        let points = song.current.expandedControls.filter { $0.kind == kind }
        let live = recording.filter { $0.kind == kind }
        let current = points.last { Double($0.tick) * scale <= playhead }?.value ?? kind.neutral
        HStack(spacing: 0) {
            VStack(spacing: 5) {
                MIDILaneMenu(parameter: $parameter)
                Text(String(readout ?? live.last?.value ?? current))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(tint)
                HStack(spacing: 1) {
                    tool(.pencil, "pencil", "Draw")
                    tool(.ramp, "line.diagonal", "Ramp")
                }
                HStack(spacing: 1) {
                    tool(.erase, "eraser", "Erase")
                    Button {
                        mode = .ramp
                        showsRamp = true
                    } label: {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 10))
                            .frame(width: 21, height: 16)
                            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ramp Settings")
                    .help("Choose curve, snap to grid or fill the selected time range")
                    .popover(isPresented: $showsRamp) { rampSettings }
                }
            }
            .frame(width: 52)
            GeometryReader { proxy in
                Canvas { context, size in
                    drawGrid(&context, size: size)
                    draw(points, in: &context, size: size, color: tint, initial: true)
                    if !live.isEmpty { draw(live, in: &context, size: size, color: .red, initial: false) }
                    context.fill(Path(CGRect(x: playhead - scrollX, y: 0, width: 1, height: size.height)), with: .color(.white))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { drag in update(drag.location, size: proxy.size) }
                    .onEnded { _ in finish() })
                .accessibilityLabel(parameter.rawValue + " Lane")
                .accessibilityValue("\(song.current.title) · \(points.count) events · \(readout ?? current)")
                .help("\(song.current.title) · \(parameter.rawValue) · Drag to draw, ramp or erase events")
            }
        }
        .frame(height: 90)
        .background(Color(white: 0.09))
        .overlay(alignment: .top) { Divider() }
        .onDisappear { finish() }
    }

    private var rampSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(parameter.rawValue) Ramp").font(.headline)
            Picker("Shape", selection: $curve) {
                ForEach(MIDIControlStroke.Curve.allCases, id: \.self) { Text($0.rawValue) }
            }
            Picker("Resolution", selection: $snapRamp) {
                Text("Free · 8 ticks").tag(false)
                Text("Editor Grid · \(grid) ticks").tag(true)
            }
            Text("Drag in the lane to draw a ramp.").foregroundStyle(.secondary)
            Divider()
            if let selection, selection.count > 1 {
                Text("\(song.meter.position(selection.lowerBound)) – \(song.meter.position(selection.upperBound))")
                    .font(.caption.monospacedDigit())
                endpoint("From", $startFraction)
                endpoint("To", $endFraction)
                HStack {
                    Button("Reverse") {
                        let start = startFraction
                        startFraction = endFraction
                        endFraction = start
                    }
                    Spacer()
                    Button("Fill Selection") {
                        let ramp = MIDIControlStroke(song.current, kind: kind, end: song.endTick, mode: .ramp,
                                                     curve: curve, grid: snapRamp ? grid : nil)
                        let result = ramp.filling(selection, from: value(startFraction), to: value(endFraction))
                        if result != song.current {
                            editing(true)
                            song.current = result
                            editing(false)
                        }
                        showsRamp = false
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Text("Select a time range to fill it with a ramp.").foregroundStyle(.secondary)
            }
        }
        .padding(14).frame(width: 292)
    }

    private func value(_ fraction: Double) -> Int {
        kind.range.lowerBound + Int((Double(kind.range.count - 1) * fraction).rounded())
    }

    private func endpoint(_ label: String, _ fraction: Binding<Double>) -> some View {
        HStack {
            Text(label).frame(width: 36, alignment: .leading)
            Slider(value: fraction, in: 0...1, step: 1 / Double(kind.range.count - 1))
                .accessibilityLabel(label)
                .accessibilityValue(String(value(fraction.wrappedValue)))
            Text(String(value(fraction.wrappedValue))).monospacedDigit().frame(width: 48, alignment: .trailing)
        }
    }

    private func tool(_ value: MIDIControlStroke.Mode, _ image: String, _ label: String) -> some View {
        Button { mode = value } label: {
            Image(systemName: image).font(.system(size: 10, weight: .medium))
                .frame(width: 21, height: 16)
                .foregroundStyle(mode == value ? Color.black : Color.white)
                .background(mode == value ? tint : .white.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label + " " + parameter.rawValue)
        .accessibilityValue(mode == value ? "Selected" : "Off")
        .help(label + " " + parameter.rawValue)
    }

    private func update(_ location: CGPoint, size: CGSize) {
        let end = song.endTick
        let tick = Int(((location.x + scrollX) / scale).rounded())
        if stroke == nil {
            guard (0..<end).contains(tick) else { return }
            editing(true)
            stroke = MIDIControlStroke(song.current, kind: kind, end: end, mode: mode,
                                       curve: curve, grid: snapRamp ? grid : nil)
        }
        let fraction = min(1, max(0, (location.y - inset) / max(1, size.height - 2 * inset)))
        let raw = Double(kind.range.upperBound) - fraction * Double(kind.range.upperBound - kind.range.lowerBound)
        let centered = (kind == .bend || kind == .pan) && abs(fraction - 0.5) < 0.025
        let value = centered ? kind.neutral : Int(raw.rounded())
        readout = value
        var track = song.current
        stroke?.draw(&track, tick: tick, value: value, tolerance: Int(4 / scale))
        if track != song.current { song.current = track }
    }

    private func finish() {
        guard stroke != nil else { return }
        stroke = nil
        readout = nil
        editing(false)
    }

    private func height(_ value: Int, in size: CGSize) -> Double {
        let ratio = Double(kind.range.upperBound - value) / Double(kind.range.upperBound - kind.range.lowerBound)
        return inset + ratio * (size.height - 2 * inset)
    }

    private func drawGrid(_ context: inout GraphicsContext, size: CGSize) {
        MIDIRollGrid(song: song, beatWidth: beatWidth).drawLines(in: &context, size: size, scrollX: scrollX)
        if let selection {
            let rect = CGRect(x: Double(selection.lowerBound) * scale - scrollX, y: 0,
                              width: Double(selection.count) * scale, height: size.height)
            context.fill(Path(rect), with: .color(tint.opacity(0.12)))
        }
        for value in [kind.range.lowerBound, kind.range.upperBound, kind == .sustain ? 64 : kind.neutral] {
            context.fill(Path(CGRect(x: 0, y: height(value, in: size), width: size.width, height: 1)),
                         with: .color(.white.opacity(value == kind.neutral ? 0.23 : 0.12)))
        }
    }

    private func draw(_ points: [MIDIControlPoint], in context: inout GraphicsContext,
                      size: CGSize, color: Color, initial: Bool) {
        let end = MIDIRollGrid(song: song, beatWidth: beatWidth).width
        let right = min(size.width, (initial ? end : min(end, playhead)) - scrollX)
        guard right >= 0 else { return }
        var line = Path()
        var y = height(kind.neutral, in: size)
        let zero = y
        var handles = Path()
        var lastX = -10.0
        for point in points {
            let x = Double(point.tick) * scale - scrollX
            if x > right { break }
            let next = height(point.value, in: size)
            if x < 0 { y = next; continue }
            if line.isEmpty { line.move(to: CGPoint(x: initial ? 0 : x, y: y)) }
            line.addLine(to: CGPoint(x: x, y: y))
            line.addLine(to: CGPoint(x: x, y: next))
            if x - lastX > 5 {
                handles.addEllipse(in: CGRect(x: x - 2.5, y: next - 2.5, width: 5, height: 5))
                lastX = x
            }
            y = next
        }
        if line.isEmpty { line.move(to: CGPoint(x: 0, y: y)) }
        line.addLine(to: CGPoint(x: right, y: y))
        context.stroke(line, with: .color(color), lineWidth: 1.5)
        line.addLine(to: CGPoint(x: right, y: zero))
        line.addLine(to: CGPoint(x: 0, y: zero))
        line.closeSubpath()
        context.fill(line, with: .color(color.opacity(0.13)))
        context.fill(handles, with: .color(color))
    }
}
