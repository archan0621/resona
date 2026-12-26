import SwiftUI

struct SessionPreview: View {
    let notes: [MIDINote]
    let ticks: Range<Int>
    let tick: Int
    let role: SessionRole
    var meter: MIDIMeter = .common
    let seek: (Int) -> Void

    private let amber = Color(red: 1, green: 0.71, blue: 0.22)
    private let ruler: CGFloat = 17

    private var title: String {
        switch role {
        case .drums: "Drum pattern"
        case .bass: "Bass line"
        case .keys: "Keyboard part"
        }
    }

    var body: some View {
        let visible = notes.filter {
            $0.durationTicks > 0 && $0.startTick < ticks.upperBound &&
                $0.startTick + $0.durationTicks > ticks.lowerBound && !ticks.isEmpty
        }
        GeometryReader { proxy in
            Canvas { context, size in
                guard !ticks.isEmpty, size.width > 0, size.height > ruler else { return }
                let scale = size.width / CGFloat(ticks.count)
                drawGrid(&context, size: size, scale: scale)
                if visible.isEmpty {
                    context.draw(Text("No notes in this range").font(.caption).foregroundColor(.white.opacity(0.65)),
                                 at: CGPoint(x: size.width / 2, y: (size.height + ruler) / 2))
                } else {
                    drawNotes(visible, in: &context, size: size, scale: scale)
                }
                if ticks.contains(tick) {
                    let x = min(size.width - 1, CGFloat(tick - ticks.lowerBound) * scale)
                    context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.white))
                    var cap = Path()
                    cap.move(to: CGPoint(x: x - 5, y: 0))
                    cap.addLine(to: CGPoint(x: x + 5, y: 0))
                    cap.addLine(to: CGPoint(x: x, y: 7))
                    cap.closeSubpath()
                    context.fill(cap, with: .color(.white))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in
                guard !ticks.isEmpty, proxy.size.width > 0 else { return }
                let fraction = min(1, max(0, point.x / proxy.size.width))
                let offset = Int((fraction * CGFloat(ticks.count)).rounded())
                seek(min(ticks.upperBound - 1, ticks.lowerBound + offset))
            }
        }
        .frame(minHeight: 80, idealHeight: 120, maxHeight: 180)
        .background(LinearGradient(colors: [Color(white: 0.15), Color(white: 0.09)],
                                   startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.12)).allowsHitTesting(false))
        .help("Click to move the playhead")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title + " preview")
        .accessibilityValue(summary(count: visible.count))
        .accessibilityHint("Adjust to move the playhead by one beat.")
        .accessibilityAdjustableAction { direction in
            guard !ticks.isEmpty else { return }
            let first = ticks.lowerBound
            let last = ticks.upperBound - 1
            guard ticks.contains(tick) else {
                seek(tick < first ? first : last)
                return
            }
            let beat = meter.beat(at: tick)
            let previous = meter.tick(atBeat: beat) < tick ? beat : beat - 1
            let target = meter.tick(atBeat: direction == .increment ? beat + 1 : previous)
            seek(min(last, max(first, target)))
        }
        .accessibilityAction(named: "Go to start") {
            if !ticks.isEmpty { seek(ticks.lowerBound) }
        }
    }

    private func summary(count: Int) -> String {
        guard !ticks.isEmpty else { return "Empty range" }
        let events = count == 1 ? "1 note" : "\(count) notes"
        guard ticks.contains(tick) else { return events + ", playhead outside preview" }
        let bar = meter.bar(at: tick)
        let beat = meter.beat(at: tick) - meter.beat(at: meter.tick(atBar: bar))
        return "\(events), bar \(bar + 1), beat \(beat + 1)"
    }

    private func drawGrid(_ context: inout GraphicsContext, size: CGSize, scale: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: ruler)), with: .color(.black.opacity(0.26)))
        let first = meter.bar(at: ticks.lowerBound)
        let last = meter.bar(at: ticks.upperBound - 1)
        let strideSize = max(1, Int(ceil(CGFloat(last - first + 1) * 8 / size.width)))
        var nextLabel: CGFloat = 0
        for bar in stride(from: first, through: last, by: strideSize) {
            let span = meter.range(ofBar: bar)
            let x = CGFloat(span.lowerBound - ticks.lowerBound) * scale
            let line = CGRect(x: x, y: 0, width: 1, height: size.height)
            context.fill(Path(line), with: .color(.white.opacity(0.23)))
            if x >= nextLabel, x + 24 < size.width {
                let label = Text("\(bar + 1)").font(.system(size: 10, weight: .medium).monospacedDigit())
                context.draw(label.foregroundColor(.white.opacity(0.72)), at: CGPoint(x: x + 5, y: ruler / 2), anchor: .leading)
                nextLabel = x + 36
            }
            let beat = meter.at(span.lowerBound).beatTicks
            guard strideSize == 1, CGFloat(beat) * scale >= 8 else { continue }
            for time in stride(from: span.lowerBound + beat, to: span.upperBound, by: beat) where ticks.contains(time) {
                let beatX = CGFloat(time - ticks.lowerBound) * scale
                let mark = CGRect(x: beatX, y: ruler - 4, width: 1, height: size.height - ruler + 4)
                context.fill(Path(mark), with: .color(.white.opacity(0.10)))
            }
        }
    }

    private func drawNotes(_ visible: [MIDINote], in context: inout GraphicsContext, size: CGSize, scale: CGFloat) {
        let pitches = Set(visible.map(\.pitch))
        guard let low = pitches.min(), let high = pitches.max() else { return }
        let drums = role == .drums
        var lanes: [Int: Int] = [:]
        if drums {
            for (index, pitch) in pitches.sorted(by: >).enumerated() { lanes[pitch] = index }
        }
        let rows = drums ? lanes.count : high - low + 1
        let height = size.height - ruler - 10
        let step = min(drums ? 24 : 12, height / CGFloat(rows))
        let center = (size.height + ruler) / 2
        let top = center - CGFloat(rows - 1) * step / 2
        let thickness = min(drums ? 10 : 8, max(1.5, step * 0.78))
        if drums {
            for index in lanes.values {
                let y = top + CGFloat(index) * step
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.white.opacity(0.05)))
            }
        }
        for note in visible {
            let start = max(ticks.lowerBound, note.startTick)
            let end = min(ticks.upperBound, note.startTick + note.durationTicks)
            let x = CGFloat(start - ticks.lowerBound) * scale
            let y = top + CGFloat(drums ? lanes[note.pitch, default: 0] : high - note.pitch) * step
            let length = max(2, CGFloat(end - start) * scale - 1)
            let width = drums ? min(11, max(4, length)) : length
            let rect = CGRect(x: x, y: y - thickness / 2, width: width, height: thickness)
            let intensity = 0.45 + 0.55 * Double(note.velocity) / 127
            let ink = note.isMuted ? Color.gray.opacity(0.5) : amber.opacity(intensity)
            context.fill(Path(roundedRect: rect, cornerRadius: min(2, thickness / 2)), with: .color(ink))
        }
    }
}
