import SwiftUI

struct MasterToneView: View {
    @Binding var settings: FactorySettings
    let rate: Int
    let stereo: Bool
    let spectrum: [Double]
    @State private var response = [Double]()
    @State private var drag: (band: Band, start: CGPoint)?
    private let mint = Color(red: 0.35, green: 0.89, blue: 0.78)

    init(settings: Binding<FactorySettings>, rate: Int, stereo: Bool, spectrum: [Double] = []) {
        _settings = settings
        self.rate = rate
        self.stereo = stereo
        self.spectrum = spectrum
    }

    private enum Band: String, CaseIterable {
        case bass = "Bass", mid = "Mid", treble = "Treble"

        var gain: WritableKeyPath<FactorySettings, Double> {
            switch self {
            case .bass: \.bassDB
            case .mid: \.midDB
            case .treble: \.trebleDB
            }
        }

        var frequency: WritableKeyPath<FactorySettings, Double> {
            switch self {
            case .bass: \.bassHz
            case .mid: \.midHz
            case .treble: \.trebleHz
            }
        }
    }

    private func bounds(_ band: Band) -> ClosedRange<Int> {
        switch band {
        case .bass: 40...300
        case .mid: 350...3000
        case .treble: 3200...max(3200, min(16000, Int(Double(rate) * 0.39)))
        }
    }

    private func hz(_ band: Band) -> Double {
        let value = settings[keyPath: band.frequency]
        return band == .treble ? min(value, Double(rate) * 0.39) : value
    }

    private func reset(_ bands: [Band]) {
        var next = settings
        for band in bands {
            next[keyPath: band.gain] = 0
            next[keyPath: band.frequency] = FactorySettings()[keyPath: band.frequency]
        }
        settings = next
    }

    private var responseInputs: [Double] {
        [Double(rate), settings.bassDB, settings.midDB, settings.trebleDB,
         settings.bassHz, settings.midHz, settings.trebleHz, settings.eqEnabled ? 1 : 0]
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                Toggle("EQ", isOn: $settings.eqEnabled).toggleStyle(.checkbox)
                    .fontWeight(.semibold).accessibilityLabel("Preset EQ offsets")
                    .help("Bypass EQ offsets without changing stereo width")
                Text("Offsets from preset").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Reset EQ") { reset(Band.allCases) }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(mint)
            }
            GeometryReader { proxy in
                let plot = Plot(size: proxy.size, rate: rate)
                Canvas { context, _ in draw(&context, plot) }
                    .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .gesture(gesture(plot))
                    .onTapGesture(count: 2) { point in
                        if let band = nearest(point, plot) { reset([band]) }
                    }
                    .disabled(!settings.eqEnabled)
                    .help("Drag a point to adjust frequency and gain. Double-click to reset its band.")
                    .accessibilityHidden(true)
            }
            .frame(height: 116)
            .onChange(of: responseInputs, initial: true) {
                response = settings.eqEnabled ? settings.eqCurve(rate: rate) : [0, 0]
            }
            HStack(spacing: 6) {
                ForEach(Band.allCases, id: \.self) { band in controls(band) }
            }
            .disabled(!settings.eqEnabled)
            .opacity(settings.eqEnabled ? 1 : 0.55)
            HStack(spacing: 8) {
                Text("Stereo width")
                Slider(value: $settings.width, in: 0...2, step: 0.01)
                    .accessibilityLabel("Stereo width")
                    .accessibilityValue(widthText)
                Text(widthText).monospacedDigit().frame(width: 42, alignment: .trailing)
                Button { settings.width = 1 } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.plain).accessibilityLabel("Reset stereo width").help("Reset width to 100%")
            }
            .disabled(!stereo)
            .foregroundStyle(stereo ? Color.primary : Color.secondary)
        }
        .controlSize(.small)
        .tint(mint)
    }

    private var widthText: String { stereo ? "\(Int((settings.width * 100).rounded()))%" : "Mono" }

    private func controls(_ band: Band) -> some View {
        let gain = settings[keyPath: band.gain]
        let dbText = gain == 0 ? "0.0 dB" : String(format: "%+.1f dB", gain)
        let frequencyText = "\(Int(hz(band).rounded())) Hz"
        let limits = bounds(band)
        return VStack(spacing: 3) {
            Text(band.rawValue).font(.caption.weight(.medium))
                .foregroundStyle(drag?.band == band ? mint : Color.secondary)
            HStack(spacing: 4) {
                Text(dbText).frame(width: 57, alignment: .trailing)
                Stepper(band.rawValue + " gain", value: Binding(
                    get: { Int((settings[keyPath: band.gain] * 10).rounded()) },
                    set: { settings[keyPath: band.gain] = Double($0) / 10 }
                ), in: -60...60).labelsHidden().accessibilityValue(dbText)
            }
            HStack(spacing: 4) {
                Text(frequencyText).frame(width: 57, alignment: .trailing)
                Stepper(band.rawValue + " frequency", value: Binding(
                    get: { max(limits.lowerBound, Int(hz(band).rounded())) },
                    set: { settings[keyPath: band.frequency] = Double($0) }
                ), in: limits).labelsHidden().accessibilityValue(frequencyText)
                    .disabled(limits.lowerBound == limits.upperBound)
            }
        }
        .font(.caption.monospacedDigit()).controlSize(.mini)
        .frame(maxWidth: .infinity)
    }

    private struct Plot {
        let rect: CGRect
        let span: Double

        init(size: CGSize, rate: Int) {
            rect = CGRect(x: 24, y: 11, width: max(1, size.width - 35), height: size.height - 36)
            span = log(min(20_000, 0.49 * Double(rate)) / 20)
        }

        func x(_ hz: Double) -> CGFloat { rect.minX + rect.width * log(hz / 20) / span }
        func y(_ db: Double) -> CGFloat { rect.midY - db * rect.height / 12 }
        func frequency(_ x: CGFloat) -> Double { 20 * exp(span * (x - rect.minX) / rect.width) }
    }

    private func node(_ band: Band, _ plot: Plot) -> CGPoint {
        CGPoint(x: plot.x(hz(band)), y: plot.y(settings[keyPath: band.gain]))
    }

    private func nearest(_ point: CGPoint, _ plot: Plot) -> Band? {
        func distance(_ band: Band) -> Double {
            let p = node(band, plot)
            return hypot(p.x - point.x, p.y - point.y)
        }
        guard let closest = Band.allCases.min(by: { distance($0) < distance($1) }),
              distance(closest) < 18 else { return nil }
        return closest
    }

    private func gesture(_ plot: Plot) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { event in
                if drag == nil, let band = nearest(event.startLocation, plot) {
                    drag = (band, node(band, plot))
                }
                guard let (band, start) = drag else { return }
                var next = settings
                let y = start.y + event.translation.height
                let db = Double((plot.rect.midY - y) * 12 / plot.rect.height)
                next[keyPath: band.gain] = (max(-6, min(6, db)) * 10).rounded() / 10
                let limits = bounds(band)
                if limits.lowerBound < limits.upperBound {
                    let x = start.x + event.translation.width
                    let hz = plot.frequency(x).rounded()
                    let target = min(Double(limits.upperBound), max(Double(limits.lowerBound), hz))
                    if target != self.hz(band).rounded() {
                        next[keyPath: band.frequency] = target
                    }
                }
                settings = next
            }
            .onEnded { _ in drag = nil }
    }

    private func draw(_ context: inout GraphicsContext, _ plot: Plot) {
        let rect = plot.rect
        func label(_ text: String) -> Text {
            Text(text).font(.system(size: 9).monospacedDigit()).foregroundColor(.white.opacity(0.58))
        }
        for db in [-6, -3, 0, 3, 6] {
            let y = plot.y(Double(db))
            let line = CGRect(x: rect.minX, y: y, width: rect.width, height: 0.75)
            context.fill(Path(line), with: .color(.white.opacity(db == 0 ? 0.3 : 0.1)))
            if db % 6 == 0 {
                context.draw(label(db > 0 ? "+6" : String(db)), at: CGPoint(x: 18, y: y), anchor: .trailing)
            }
        }
        for hz in [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000] {
            let x = plot.x(Double(hz))
            guard x <= rect.maxX else { continue }
            let line = CGRect(x: x, y: rect.minY, width: 0.5, height: rect.height)
            context.fill(Path(line), with: .color(.white.opacity(0.11)))
            let text = hz >= 1000 ? "\(hz / 1000)k" : String(hz)
            context.draw(label(text), at: CGPoint(x: x, y: rect.maxY + 15))
        }
        if spectrum.count > 1 {
            var area = Path()
            area.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            for (i, value) in spectrum.enumerated() {
                let x = rect.minX + rect.width * Double(i) / Double(spectrum.count - 1)
                let db = value.isFinite ? max(-90, min(0, value)) : -90
                area.addLine(to: CGPoint(x: x, y: rect.minY - db * rect.height / 90))
            }
            area.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [.cyan.opacity(0.48), .blue.opacity(0.10)]),
                                                    startPoint: CGPoint(x: rect.midX, y: rect.minY),
                                                    endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
        }
        guard settings.eqEnabled else { return }
        if response.count > 1 {
            var line = Path()
            for (i, value) in response.enumerated() {
                let x = rect.minX + rect.width * Double(i) / Double(response.count - 1)
                let p = CGPoint(x: x, y: plot.y(value))
                if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            context.stroke(line, with: .color(mint), lineWidth: 1.8)
        }
        for band in Band.allCases {
            let p = node(band, plot)
            // A shelf's corner gain differs from the user-set plateau gain.
            if response.count > 1 {
                let fraction = max(0, min(1, (p.x - rect.minX) / rect.width))
                let i = Int((fraction * CGFloat(response.count - 1)).rounded())
                var guide = Path()
                guide.move(to: p)
                guide.addLine(to: CGPoint(x: p.x, y: plot.y(response[i])))
                context.stroke(guide, with: .color(mint.opacity(0.7)),
                               style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            }
            let radius: CGFloat = drag?.band == band ? 5.5 : 4.5
            let handle = Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius,
                                                width: 2 * radius, height: 2 * radius))
            context.fill(handle, with: .color(Color(white: 0.12)))
            context.stroke(handle, with: .color(mint), lineWidth: 2)
        }
    }
}
