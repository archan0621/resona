import SwiftUI

extension MIDIMeter {
    /// Each downbeat starts a division, even if the preceding bar ends with a shorter one.
    func cell(at tick: Int, step: Int) -> Range<Int> {
        precondition(tick >= 0 && step > 0)
        let offset = tick % barTicks
        let start = tick - offset % step
        return start..<(start + min(step, barTicks - start % barTicks))
    }
}

/// Project positions are measured in bars. Only drawing and gestures use points.
struct ArrangementViewport: Equatable {
    let bars: Int
    let width: Double
    let zoom: Double
    let start: Double
    let meter: MIDIMeter

    init(bars: Int, width: Double, zoom: Double = 0, start: Double = 0, meter: MIDIMeter = .common) {
        self.meter = meter
        self.bars = max(1, bars)
        self.width = max(1, width)
        self.zoom = min(1, max(0, zoom))
        let count = Double(self.bars)
        let span = count / pow(count * Double(meter.numerator), self.zoom)
        self.start = min(count - span, max(0, start))
    }

    var span: Double { Double(bars) / pow(Double(bars * meter.numerator), zoom) }
    var barWidth: Double { width / span }
    var end: Double { start + span }
    var visible: Range<Int> {
        // Suppress phantom bars at exact boundaries after logarithmic zoom conversion.
        Int(floor(start + 1e-9))..<min(bars, Int(ceil(end - 1e-9)))
    }
    var labelInterval: Int { 1 << max(0, Int(ceil(log2(34 / barWidth)))) }

    func x(_ bar: Double) -> Double { (bar - start) * barWidth }
    func position(_ x: Double) -> Double { start + x / barWidth }
    func bar(at x: Double) -> Int { max(0, min(bars - 1, Int(floor(position(x))))) }
    func beatTick(at x: Double) -> Int {
        snappedTick(at: x, step: meter.beatTicks)
    }

    func zoomed(to value: Double, at x: Double) -> Self {
        let target = Self(bars: bars, width: width, zoom: value, meter: meter)
        let anchor = min(width, max(0, x))
        return target.scrolled(to: position(anchor) - anchor / target.barWidth)
    }

    func fitting(_ ticks: Range<Int>) -> Self {
        guard bars * meter.numerator > 1 else { return self }
        let unit = Double(meter.barTicks)
        let requested = Double(ticks.count) / unit
        let span = max(1 / Double(meter.numerator), requested)
        let level = log(Double(bars) / span) / log(Double(bars * meter.numerator))
        let origin = Double(ticks.lowerBound) / unit - (span - requested) / 2
        return Self(bars: bars, width: width, zoom: level, start: origin, meter: meter)
    }

    func scrolled(to bar: Double) -> Self {
        Self(bars: bars, width: width, zoom: zoom, start: bar, meter: meter)
    }

    func following(_ bar: Double) -> Self {
        (start..<end).contains(bar) ? self : scrolled(to: bar - span * 0.1)
    }
}

struct ArrangementScrollBar: View {
    let viewport: ArrangementViewport
    let move: (Double) -> Void
    @State private var origin: Double?

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let thumb = min(width, max(28, width * viewport.span / Double(viewport.bars)))
            let limit = Double(viewport.bars) - viewport.span
            let scale = limit > 0 ? (width - thumb) / limit : 0
            let left = viewport.start * scale
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.35))
                Capsule().fill(.white.opacity(origin == nil ? 0.29 : 0.52))
                    .frame(width: thumb).offset(x: left)
            }
            .frame(height: 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard scale > 0 else { return }
                if origin == nil {
                    let x = value.startLocation.x
                    origin = (left...left + thumb).contains(x) ? left : x - thumb / 2
                }
                move(((origin ?? left) + value.translation.width) / scale)
            }.onEnded { _ in origin = nil })
        }
        .accessibilityElement()
        .accessibilityLabel("Arrangement scroll")
        .accessibilityValue("Bar \(viewport.visible.lowerBound + 1)")
        .accessibilityAdjustableAction { direction in
            move(viewport.start + viewport.span * (direction == .increment ? 0.5 : -0.5))
        }
    }
}

/// Observe only the timeline under the pointer. Vertical wheel events stay with the track list.
struct ArrangementInput: NSViewRepresentable {
    let handle: (NSEvent, CGFloat) -> Bool
    final class Coordinator {
        var monitor: Any?
        var handle: (NSEvent, CGFloat) -> Bool
        init(_ handle: @escaping (NSEvent, CGFloat) -> Bool) { self.handle = handle }
    }
    func makeCoordinator() -> Coordinator { Coordinator(handle) }
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) {
            [weak view, weak coordinator] event in
            guard let view, !view.isHiddenOrHasHiddenAncestor, let window = view.window,
                  event.window === window, window.isKeyWindow else { return event }
            let point = view.convert(event.locationInWindow, from: nil)
            guard view.visibleRect.contains(point) else { return event }
            return coordinator?.handle(event, point.x) == true ? nil : event
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { context.coordinator.handle = handle }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
    }
}

enum ArrangementSnap: String, CaseIterable {
    case smart = "Smart"
    case bar = "Bar"
    case beat = "Beat"
    case division = "Division"
    case tick = "Tick"

    func step(barWidth: Double, division: Int, meter: MIDIMeter = .common) -> Int {
        switch self {
        case .bar: return meter.barTicks
        case .beat: return meter.beatTicks
        case .division: return min(meter.barTicks, max(1, division))
        case .tick: return 1
        case .smart:
            let unit = meter.barTicks
            var step = meter.beatTicks
            while step >= 60 && barWidth * Double(step / 2) / Double(unit) >= 18 { step /= 2 }
            return barWidth * Double(step) / Double(unit) >= 18 ? step : unit
        }
    }
}

extension ArrangementViewport {
    func xForTick(_ tick: Int) -> Double {
        x(Double(tick) / Double(meter.barTicks))
    }

    func tickWidth(_ duration: Int) -> Double {
        Double(duration) / Double(meter.barTicks) * barWidth
    }

    func tickDelta(_ distance: Double, step: Int) -> Int {
        Int((distance / tickWidth(step)).rounded()) * step
    }

    func selection(from a: Double, to b: Double, step: Int) -> Range<Int> {
        let first = cell(at: min(a, b), step: step)
        let last = cell(at: max(a, b), step: step)
        return first.lowerBound..<last.upperBound
    }

    func snappedTick(at x: Double, step: Int) -> Int {
        cell(at: x, step: step).lowerBound
    }

    private func cell(at x: Double, step: Int) -> Range<Int> {
        let unit = meter.barTicks
        let tick = min(bars * unit - 1, max(0, Int(floor(position(x) * Double(unit) + 1e-8))))
        return meter.cell(at: tick, step: step)
    }
}

struct RegionMarquee {
    let box: CGRect
    let selection: Set<RegionKey>
    let initial: Set<RegionKey>

    init(from start: CGPoint, to end: CGPoint, track: Int, height: Double,
         view: ArrangementViewport, song: MIDIComposition, initial: Set<RegionKey>) {
        self.initial = initial
        let box = CGRect(x: min(start.x, end.x), y: Double(track) * height + min(start.y, end.y),
                         width: max(1, abs(end.x - start.x)), height: max(1, abs(end.y - start.y)))
        self.box = box
        var hits = initial
        let first = max(0, Int(floor(box.minY / height)))
        let last = min(song.tracks.count - 1, Int(floor(box.maxY / height)))
        if first <= last {
            for index in first...last {
                let part = song.tracks[index]
                guard !part.isPlaceholder else { continue }
                for block in part.regions {
                    let rect = CGRect(x: view.xForTick(block.startTick), y: Double(index) * height + 8,
                                      width: view.tickWidth(block.durationTicks), height: height - 16)
                    if box.intersects(rect) {
                        hits.insert(RegionKey(track: part.id, region: block.id))
                    }
                }
            }
        }
        selection = hits
    }
}
