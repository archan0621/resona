import SwiftUI

private extension ChannelEQ.Kind {
    var color: Color {
        switch self {
        case .highPass: .red
        case .lowShelf: .orange
        case .lowMid: .yellow
        case .mid: .green
        case .highMid: .mint
        case .presence: .cyan
        case .highShelf: .indigo
        case .lowPass: .pink
        }
    }
}

private enum EQPlot {
    static func x(_ hz: Double) -> Double { log10(hz / 20) / 3 }
    static func frequency(_ x: Double) -> Double { min(20000, max(20, 20 * pow(1000, x))) }
    static func y(_ db: Double) -> Double { 0.5 - db / 36 }
    static func gain(_ y: Double) -> Double { min(18, max(-18, (0.5 - y) * 36)) }

    static func path(_ points: [Double], size: CGSize) -> Path {
        var path = Path()
        for (index, db) in points.enumerated() {
            let point = CGPoint(x: size.width * Double(index) / Double(max(1, points.count - 1)),
                                y: size.height * y(min(60, max(-60, db))))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

struct ChannelEQSlot: View {
    let title: String
    @Binding var value: ChannelEQ?
    let open: () -> Void
    @State private var response = [Double]()

    private var setting: ChannelEQ {
        guard let value, value.valid else { return ChannelEQ() }
        return value
    }

    var body: some View {
        Button(action: open) {
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.075))
                if response.isEmpty {
                    Text("EQ").foregroundStyle(.secondary)
                } else {
                    Canvas { context, size in
                        let path = EQPlot.path(response, size: size)
                        context.stroke(path, with: .color(setting.bypassed ? .gray : .cyan), lineWidth: 1.3)
                    }.clipped()
                }
            }
            .frame(height: 24)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) Channel EQ")
        .accessibilityValue(setting.active ? "On" : "Off")
        .help("Channel EQ · Click to edit · Right-click to bypass or reset")
        .contextMenu {
            Button(setting.bypassed ? "Enable EQ" : "Bypass EQ") { value?.bypassed.toggle() }.disabled(value == nil)
            Button("Reset EQ") { value = nil }.disabled(value == nil)
        }
        .onChange(of: value, initial: true) {
            response = value == nil ? [] : EQResponse.shared.measure(setting, frequencies: (0...320).map {
                EQPlot.frequency(Double($0) / 320)
            })
        }
    }
}

enum EQTarget: Hashable {
    case track(UUID), output

    func title(in song: MIDIComposition) -> String? {
        switch self {
        case .output: return "Stereo Out"
        case .track(let id):
            return song.tracks.first { $0.id == id }?.title ?? song.stems.first { $0.id == id }?.name
        }
    }

    func binding(in song: Binding<MIDIComposition>) -> Binding<ChannelEQ> {
        Binding(get: {
            let project = song.wrappedValue
            let value: ChannelEQ?
            switch self {
            case .output: value = project.outputEQ
            case .track(let id):
                value = project.tracks.first { $0.id == id }?.equalizer ?? project.stems.first { $0.id == id }?.equalizer
            }
            if let value, value.valid { return value }
            return ChannelEQ()
        }, set: { new in
            let value = new == ChannelEQ() ? nil : new
            switch self {
            case .output: song.wrappedValue.outputEQ = value
            case .track(let id):
                if let index = song.wrappedValue.tracks.firstIndex(where: { $0.id == id }) {
                    song.wrappedValue.tracks[index].equalizer = value
                } else if let index = song.wrappedValue.stems.firstIndex(where: { $0.id == id }) {
                    song.wrappedValue.stems[index].equalizer = value
                }
            }
        })
    }
}

struct ChannelEQEditor: View {
    let title: String
    @Binding var eq: ChannelEQ
    let editing: (Bool) -> Void
    let close: () -> Void
    @State private var response = [Double]()
    @State private var offset = CGSize.zero
    @GestureState private var translation = CGSize.zero
    @State private var selection = ChannelEQ.Kind.highMid
    @State private var dragging: ChannelEQ.Kind?
    @State private var adjusting = false
    @State private var alternate: ChannelEQ?
    private var band: ChannelEQ.Band { eq.bands[selection.rawValue] }

    var body: some View {
        GeometryReader { proxy in
            let x = max(0, (proxy.size.width - 664) / 2)
            let y = max(0, (proxy.size.height - 380) / 2)
            panel
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.22)))
                .shadow(color: .black.opacity(0.6), radius: 22, y: 10)
                .position(x: proxy.size.width / 2 + min(x, max(-x, offset.width + translation.width)),
                          y: proxy.size.height / 2 + min(y, max(-y, offset.height + translation.height)))
                .onChange(of: eq, initial: true) {
                    response = EQResponse.shared.measure(eq, frequencies: (0...480).map { EQPlot.frequency(Double($0) / 480) })
                }
                .onChange(of: translation) { _, _ in
                    offset.width = min(x, max(-x, offset.width))
                    offset.height = min(y, max(-y, offset.height))
                }
        }
    }

    private var panel: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Button { eq.bypassed.toggle() } label: { Image(systemName: "power") }
                    .tint(eq.bypassed ? .gray : .blue).accessibilityLabel("EQ Power")
                    .accessibilityValue(eq.bypassed ? "Off" : "On")
                HStack {
                    Text("Channel EQ").fontWeight(.semibold)
                    Text(title).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($translation) { event, state, _ in state = event.translation }
                    .onEnded { event in
                        offset.width += event.translation.width
                        offset.height += event.translation.height
                    })
                Button("Compare") {
                    let previous = eq
                    eq = alternate ?? ChannelEQ()
                    alternate = previous
                }.help("Swap the current settings with the alternate curve, initially flat")
                Button("Reset") { alternate = eq; eq = ChannelEQ() }
                Button(action: close) { Image(systemName: "xmark") }.accessibilityLabel("Close EQ")
            }
            HStack(spacing: 5) {
                ForEach(ChannelEQ.Kind.allCases, id: \.self) { kind in
                    let enabled = eq.bands[kind.rawValue].enabled
                    Button {
                        selection = kind
                        eq.bands[kind.rawValue].enabled.toggle()
                    } label: {
                        Text(kind.name).font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(enabled ? kind.color : .secondary)
                            .frame(maxWidth: .infinity).frame(height: 22)
                            .background(kind.color.opacity(enabled ? 0.14 : 0.02), in: RoundedRectangle(cornerRadius: 4))
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(kind.color.opacity(selection == kind ? 1 : 0.22)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(enabled ? "On" : "Off")
                    .help("Enable or bypass \(kind.name)")
                }
            }
            plot
            HStack(spacing: 18) {
                Picker("Band", selection: $selection) {
                    ForEach(ChannelEQ.Kind.allCases, id: \.self) { Text($0.name).tag($0) }
                }.labelsHidden().frame(width: 101)
                control("Frequency", value: String(format: "%.0f Hz", band.frequency),
                        binding: Binding(get: { EQPlot.x(band.frequency) }, set: { adjust(\.frequency, EQPlot.frequency($0)) }),
                        range: 0...1)
                control("Gain", value: String(format: "%+.1f dB", band.gain),
                        binding: Binding(get: { band.gain }, set: { adjust(\.gain, $0) }), range: -18...18)
                    .disabled(selection.isCut)
                control("Width", value: String(format: "%.2f oct", band.width),
                        binding: Binding(get: { band.width }, set: { adjust(\.width, $0) }), range: 0.05...5)
                    .disabled(selection.filter != .parametric)
                Divider().frame(height: 34)
                control("Output", value: String(format: "%+.1f dB", eq.gain), binding: $eq.gain, range: -18...18)
            }
        }
        .onDisappear { if adjusting { editing(false) } }
        .font(.system(size: 12)).controlSize(.small)
        .padding(16).frame(width: 664)
        .background(Color(white: 0.15)).environment(\.colorScheme, .dark)
    }

    private func adjust(_ key: WritableKeyPath<ChannelEQ.Band, Double>, _ value: Double) {
        var next = eq
        next.bands[selection.rawValue][keyPath: key] = value
        next.bands[selection.rawValue].enabled = true
        eq = next
    }

    private func setEditing(_ active: Bool) {
        adjusting = active
        editing(active)
    }

    private func control(_ label: String, value: String, binding: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer(minLength: 1)
                Text(value).monospacedDigit()
            }.font(.system(size: 10))
            Slider(value: binding, in: range, onEditingChanged: setEditing)
                .tint(label == "Output" ? .white : selection.color)
                .accessibilityLabel(label).accessibilityValue(value)
        }
    }

    private func position(_ kind: ChannelEQ.Kind, _ size: CGSize) -> CGPoint {
        let point = eq.bands[kind.rawValue]
        return CGPoint(x: EQPlot.x(point.frequency) * size.width,
                       y: EQPlot.y(kind.isCut ? -3 : point.gain) * size.height)
    }

    private var plot: some View {
        GeometryReader { proxy in
            let size = proxy.size
            Canvas { context, size in
                drawGrid(&context, size: size)
                let curve = EQPlot.path(response, size: size)
                var fill = curve
                fill.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                fill.addLine(to: CGPoint(x: 0, y: size.height / 2))
                fill.closeSubpath()
                context.fill(fill, with: .color(selection.color.opacity(0.16)))
                context.stroke(curve, with: .color(.white), lineWidth: 1.6)
            }.clipped()
            ForEach(ChannelEQ.Kind.allCases, id: \.self) { kind in
                let point = eq.bands[kind.rawValue]
                Circle().fill(point.enabled ? kind.color : Color(white: 0.13))
                    .overlay(Circle().stroke(selection == kind ? .white : kind.color, lineWidth: 1.5))
                    .frame(width: selection == kind ? 13 : 10, height: selection == kind ? 13 : 10)
                    .position(position(kind, size))
                    .accessibilityLabel(kind.name + " Point")
                    .accessibilityValue(String(format: "%.0f Hz, %+.1f dB", point.frequency, point.gain))
            }
        }
        .frame(height: 203)
        .opacity(eq.bypassed ? 0.48 : 1)
        .padding(.horizontal, 12).padding(.vertical, 14)
        .background(Color(white: 0.073), in: RoundedRectangle(cornerRadius: 6))
        .overlay { dragSurface.padding(.horizontal, 12).padding(.vertical, 14) }
    }

    private var dragSurface: some View {
        GeometryReader { proxy in
            let size = proxy.size
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    if dragging == nil {
                        let start = event.startLocation
                        let nearest = ChannelEQ.Kind.allCases.min { a, b in
                            let p = position(a, size), q = position(b, size)
                            return hypot(p.x - start.x, p.y - start.y) < hypot(q.x - start.x, q.y - start.y)
                        } ?? selection
                        selection = nearest
                        dragging = nearest
                        setEditing(true)
                    }
                    guard let dragging, abs(event.translation.width) + abs(event.translation.height) > 1 else { return }
                    var next = eq
                    let i = dragging.rawValue
                    next.bands[i].enabled = true
                    next.bands[i].frequency = EQPlot.frequency(event.location.x / size.width)
                    if !dragging.isCut { next.bands[i].gain = EQPlot.gain(event.location.y / size.height) }
                    eq = next
                }.onEnded { _ in dragging = nil; setEditing(false) })
        }
    }

    private func drawGrid(_ context: inout GraphicsContext, size: CGSize) {
        for hz in [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000] {
            let x = EQPlot.x(Double(hz)) * size.width
            context.fill(Path(CGRect(x: x, y: 0, width: 0.5, height: size.height)), with: .color(.white.opacity(0.2)))
            let label = hz >= 1000 ? "\(hz / 1000)k" : "\(hz)"
            context.draw(Text(label).font(.system(size: 9)).foregroundColor(.gray),
                         at: CGPoint(x: min(size.width - 10, max(8, x)), y: size.height - 5))
        }
        for db in stride(from: -18, through: 18, by: 6) {
            let y = EQPlot.y(Double(db)) * size.height
            context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.5)),
                         with: .color(.white.opacity(db == 0 ? 0.6 : 0.2)))
            if abs(db) < 18 {
                context.draw(Text("\(db)").font(.system(size: 9)).foregroundColor(.gray),
                             at: CGPoint(x: size.width - 11, y: y - 6))
            }
        }
    }
}
