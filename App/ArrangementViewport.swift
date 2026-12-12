import SwiftUI

extension MIDIMeter {
    // A partial beat ending at a signature change consumes one beat index.
    func beat(at tick: Int) -> Int {
        if tick < 0 { return (tick + 1) / beatTicks - 1 }
        guard let i = lastIndex(where: { changes[$0].tick <= tick }) else { return tick / beatTicks }
        return changeBeats[i] + (tick - changes[i].tick) / changes[i].meter.beatTicks
    }

    func tick(atBeat beat: Int) -> Int {
        guard let i = lastIndex(where: { changeBeats[$0] <= beat }) else { return beat * beatTicks }
        return changes[i].tick + (beat - changeBeats[i]) * changes[i].meter.beatTicks
    }

    /// Each downbeat starts a division, even if the preceding bar ends with a shorter one.
    func cell(at tick: Int, step: Int) -> Range<Int> {
        precondition(tick >= 0 && step > 0)
        let range = self.range(ofBar: bar(at: tick))
        let start = tick - (tick - range.lowerBound) % step
        return start..<(start + min(step, range.upperBound - start))
    }

    /// Keep the part of the fixed edge's snap cell that lies inside the original region.
    func trimMinimum(in range: Range<Int>, leading: Bool, step: Int) -> Int {
        guard !range.isEmpty else { return 0 }
        let fixed = leading ? range.upperBound - 1 : range.lowerBound
        return cell(at: fixed, step: step).clamped(to: range).count
    }
}

/// Scrolling uses average-bar units so the scrollbar always spans 0...bars.
/// Drawing uses actual bar boundaries on a linear tick axis.
struct ArrangementViewport: Equatable {
    let bars: Int
    let width: Double
    let zoom: Double
    let start: Double
    let meter: MIDIMeter
    let span: Double
    let endTick: Int
    private let ticksPerUnit: Double
    private let zoomRatio: Double

    init(bars: Int, width: Double, zoom: Double = 0, start: Double = 0, meter: MIDIMeter = .common) {
        self.meter = meter
        self.bars = max(1, bars)
        self.width = max(1, width)
        self.zoom = min(1, max(0, zoom))
        let count = Double(self.bars)
        let total = meter.tick(atBar: self.bars)
        endTick = total
        ticksPerUnit = Double(total) / count
        let shortest = meter.changes.reduce(meter.beatTicks) { min($0, $1.meter.beatTicks) }
        zoomRatio = max(1, Double(total) / Double(shortest))
        span = count / pow(zoomRatio, self.zoom)
        self.start = min(count - span, max(0, start))
    }

    var barWidth: Double { width / span }
    var end: Double { start + span }
    var visible: Range<Int> {
        // Suppress phantom bars at exact boundaries after logarithmic zoom conversion.
        let first = bar(at: 0)
        let limit = Int(ceil(tick(at: width) - 1e-7))
        return first..<min(bars, max(first + 1, meter.bars(covering: limit)))
    }
    var labelInterval: Int { 1 << max(0, Int(ceil(log2(34 / barWidth)))) }

    func unit(atTick tick: Int) -> Double { Double(tick) / ticksPerUnit }
    func x(_ bar: Double) -> Double {
        let whole = max(0, Int(floor(bar)))
        let fraction = bar - Double(whole)
        if fraction == 0 { return xForTick(meter.tick(atBar: whole)) }
        let range = meter.range(ofBar: whole)
        return xForTick(range.lowerBound) + fraction * tickWidth(range.count)
    }
    func position(_ x: Double) -> Double { start + x / barWidth }
    func tick(at x: Double) -> Double { position(x) * ticksPerUnit }
    private func boundedTick(at x: Double) -> Int {
        Int(min(Double(endTick - 1), max(0, floor(tick(at: x) + 1e-7))))
    }
    func bar(at x: Double) -> Int { meter.bar(at: boundedTick(at: x)) }
    func beatTick(at x: Double) -> Int {
        snappedTick(at: x, snap: .beat, division: 1)
    }

    func zoomed(to value: Double, at x: Double) -> Self {
        let target = Self(bars: bars, width: width, zoom: value, meter: meter)
        let anchor = min(width, max(0, x))
        return target.scrolled(to: position(anchor) - anchor / target.barWidth)
    }

    func fitting(_ ticks: Range<Int>) -> Self {
        guard zoomRatio > 1 else { return self }
        let requested = unit(atTick: ticks.count)
        let span = max(Double(bars) / zoomRatio, requested)
        let level = log(Double(bars) / span) / log(zoomRatio)
        let origin = unit(atTick: ticks.lowerBound) - (span - requested) / 2
        return Self(bars: bars, width: width, zoom: level, start: origin, meter: meter)
    }

    func scrolled(to unit: Double) -> Self {
        Self(bars: bars, width: width, zoom: zoom, start: unit, meter: meter)
    }

    func following(_ unit: Double) -> Self {
        (start..<end).contains(unit) ? self : scrolled(to: unit - span * 0.1)
    }

    func following(tick: Int) -> Self { following(unit(atTick: tick)) }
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
        (unit(atTick: tick) - start) * barWidth
    }

    func tickWidth(_ duration: Int) -> Double {
        unit(atTick: duration) * barWidth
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
        meter.cell(at: boundedTick(at: x), step: step)
    }

    func step(at tick: Int, snap: ArrangementSnap, division: Int) -> Int {
        let time = max(0, min(endTick - 1, tick))
        let active = meter.at(time)
        let bar = meter.range(ofBar: meter.bar(at: time))
        return min(bar.count, snap.step(barWidth: tickWidth(active.barTicks), division: division, meter: active))
    }

    private func cell(at tick: Int, snap: ArrangementSnap, division: Int) -> Range<Int> {
        meter.cell(at: tick, step: step(at: tick, snap: snap, division: division))
    }

    func snappedTick(at x: Double, snap: ArrangementSnap, division: Int) -> Int {
        cell(at: boundedTick(at: x), snap: snap, division: division).lowerBound
    }

    func selection(from a: Double, to b: Double, snap: ArrangementSnap, division: Int) -> Range<Int> {
        let first = cell(at: boundedTick(at: min(a, b)), snap: snap, division: division)
        let last = cell(at: boundedTick(at: max(a, b)), snap: snap, division: division)
        return first.lowerBound..<last.upperBound
    }

    /// Preserve the original offset within the cell while snapping to the destination grid.
    func tickDelta(_ distance: Double, from tick: Int, snap: ArrangementSnap, division: Int) -> Int {
        let origin = tick >= endTick ? endTick : cell(at: max(0, tick), snap: snap, division: division).lowerBound
        let target = Double(origin) + distance / tickWidth(1)
        if target <= 0 { return -origin }
        if target >= Double(endTick) { return endTick - origin }
        let destination = cell(at: Int(target), snap: snap, division: division)
        let half = Double(destination.lowerBound) + Double(destination.count) / 2
        let up = target > half || (target == half && distance > 0)
        return (up ? destination.upperBound : destination.lowerBound) - origin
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
