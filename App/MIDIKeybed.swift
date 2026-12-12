import SwiftUI

struct MIDIKeyLayout {
    struct Key: Identifiable {
        let pitch: Int
        let black: Bool
        let frame: CGRect
        var id: Int { pitch }
    }

    static let typingKeys: [(label: String, code: UInt16)] = [
        ("A", 0), ("W", 13), ("S", 1), ("E", 14), ("D", 2), ("F", 3),
        ("T", 17), ("G", 5), ("Y", 16), ("H", 4), ("U", 32), ("J", 38),
        ("K", 40), ("O", 31), ("L", 37), ("P", 35), (";", 41)
    ]

    static func range(basePitch: Int, typing: Bool) -> ClosedRange<Int> {
        let first = min(127, max(0, basePitch))
        return first...min(127, first + (typing ? typingKeys.count - 1 : 36))
    }

    let keys: [Key]
    let size: CGSize

    init(range: ClosedRange<Int>, size: CGSize) {
        self.size = size
        let blackClasses = [1, 3, 6, 8, 10]
        let whites = range.filter { !blackClasses.contains($0 % 12) }
        let width = size.width / Double(max(1, whites.count))
        var white = [Key]()
        var black = [Key]()
        for pitch in range {
            let x = Double(white.count) * width
            if blackClasses.contains(pitch % 12) {
                let frame = CGRect(x: x - width * 0.31, y: 0, width: width * 0.62, height: size.height * 0.62)
                black.append(Key(pitch: pitch, black: true, frame: frame))
            } else {
                white.append(Key(pitch: pitch, black: false, frame: CGRect(x: x, y: 0, width: width, height: size.height)))
            }
        }
        keys = white + black
    }

    func hit(_ point: CGPoint) -> (pitch: Int, velocity: Int)? {
        guard let key = keys.last(where: { $0.frame.contains(point) }) else { return nil }
        let depth = point.y / max(1, key.frame.height - 1)
        return (key.pitch, min(127, max(1, 1 + Int((depth * 126).rounded()))))
    }

    // Sample each crossed key during a fast sweep, including short black keys.
    func sweep(from start: CGPoint, to end: CGPoint) -> [CGPoint] {
        guard let first = keys.first, first.frame.width > 0 else { return [end] }
        let distance = abs(end.x - start.x)
        let count = min(256, max(1, Int(ceil(distance / (first.frame.width * 0.25)))))
        return (1...count).map { step in
            let t = Double(step) / Double(count)
            return CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
        }
    }

    func highlight(shift: Int, typing: Bool) -> CGRect {
        let range = Self.range(basePitch: 60 + shift * 12, typing: typing)
        guard let first = keys.first(where: { $0.pitch == range.lowerBound }),
              let last = keys.first(where: { $0.pitch == range.upperBound }) else { return .zero }
        return first.frame.union(last.frame)
    }

    func shift(at x: Double, initial: Double, shift: Int, typing: Bool) -> Int {
        let rect = highlight(shift: shift, typing: typing)
        let inside = initial >= rect.minX && initial <= rect.maxX
        let offset = inside ? initial - rect.minX : highlight(shift: 0, typing: typing).width / 2
        guard let first = keys.first, first.frame.width > 0 else { return shift }
        let octave = Int(((x - offset) / (first.frame.width * 7)).rounded())
        return min(4, max(-5, octave - 5))
    }
}

struct MIDIKeybed: View {
    let basePitch: Int
    let typing: Bool
    let pressed: Set<Int>
    let sounding: Set<Int>
    let onTouch: (Int?, Int) -> Void
    @State private var touch: Int?
    @State private var previous: CGPoint?

    static func pitch(keyCode: UInt16, basePitch: Int) -> Int? {
        guard let offset = MIDIKeyLayout.typingKeys.firstIndex(where: { $0.code == keyCode }),
              (0...127).contains(basePitch + offset) else { return nil }
        return basePitch + offset
    }

    var body: some View {
        GeometryReader { proxy in
            let range = MIDIKeyLayout.range(basePitch: basePitch, typing: typing)
            let layout = MIDIKeyLayout(range: range, size: proxy.size)
            ZStack(alignment: .topLeading) {
                Color(white: 0.085)
                ForEach(layout.keys) { key in
                    let shortcut = typing ? MIDIKeyLayout.typingKeys[key.pitch - range.lowerBound].label : nil
                    PianoKeyFace(black: key.black, pitch: key.pitch, shortcut: shortcut,
                                 down: pressed.contains(key.pitch) || touch == key.pitch,
                                 ringing: sounding.contains(key.pitch))
                        .frame(width: key.frame.width, height: key.frame.height)
                        .position(x: key.frame.midX, y: key.frame.midY)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel((shortcut.map { $0 + ", " } ?? "") + MIDINote.name(key.pitch))
                        .accessibilityValue(sounding.contains(key.pitch) ? "Sounding" : "Released")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction {
                            onTouch(key.pitch, 96)
                            onTouch(nil, 0)
                        }
                }
                LinearGradient(colors: [.black.opacity(0.32), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 6).allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    for point in layout.sweep(from: previous ?? value.startLocation, to: value.location) {
                        let hit = layout.hit(point)
                        if hit?.pitch != touch {
                            touch = hit?.pitch
                            onTouch(hit?.pitch, hit?.velocity ?? 0)
                        }
                    }
                    previous = value.location
                }
                .onEnded { _ in release() })
        }
        .onDisappear { release() }
        .onChange(of: basePitch) { _, _ in release() }
        .onChange(of: typing) { _, _ in release() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in release() }
    }

    private func release() {
        if touch != nil { onTouch(nil, 0) }
        touch = nil
        previous = nil
    }
}

private struct PianoKeyFace: View {
    let black: Bool
    let pitch: Int
    let shortcut: String?
    let down: Bool
    let ringing: Bool

    private var colors: [Color] {
        if down { return [.init(red: 0.12, green: 0.42, blue: 0.87), .init(red: 0.33, green: 0.73, blue: 1)] }
        if ringing { return [Color.blue.opacity(0.6), Color.cyan.opacity(0.65)] }
        return black ? [Color(white: 0.08), Color(white: 0.21), Color(white: 0.13)]
                     : [Color(white: 0.82), Color(white: 0.985), Color(white: 0.935)]
    }

    var body: some View {
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4)
        let bevel = down ? 1.0 : (black ? 5.0 : 3.0)
        ZStack(alignment: .bottom) {
            shape.fill(black ? Color(white: 0.04) : Color(white: 0.62))
            shape.fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
                .overlay(shape.strokeBorder(.white.opacity(black ? 0.12 : 0.5), lineWidth: 0.75))
                .padding(.bottom, bevel)
            if let shortcut {
                Text(shortcut)
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(width: black ? 25 : 28, height: 25)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color(white: black ? 0.34 : 0.2)))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.2), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.38), radius: 0.7, y: 1)
                    .padding(.bottom, bevel + (black ? 8 : 10))
            } else if pitch.isMultiple(of: 12) {
                Text(MIDINote.name(pitch)).font(.caption.bold())
                    .foregroundStyle(.black.opacity(0.58)).padding(.bottom, bevel + 9)
            }
        }
        .padding(.horizontal, black ? 0 : 0.45)
        .shadow(color: .black.opacity(black ? 0.38 : 0), radius: 1.6, y: 2)
    }
}

struct MIDIRangeNavigator: View {
    @Binding var octaveShift: Int
    let typing: Bool
    let sounding: Set<Int>
    @State private var initialShift: Int?

    var body: some View {
        GeometryReader { proxy in
            let layout = MIDIKeyLayout(range: 0...127, size: proxy.size)
            Canvas { context, _ in
                for key in layout.keys {
                    let color = key.black ? Color(white: 0.14) : Color(white: 0.77)
                    let frame = key.black ? key.frame : key.frame.insetBy(dx: 0.25, dy: 0)
                    context.fill(Path(frame), with: .color(sounding.contains(key.pitch) ? .orange : color))
                }
                let box = layout.highlight(shift: octaveShift, typing: typing)
                let outline = Path(roundedRect: box.insetBy(dx: 1, dy: 1), cornerRadius: 3)
                context.fill(outline, with: .color(.blue.opacity(0.36)))
                context.stroke(outline, with: .color(Color(red: 0.2, green: 0.63, blue: 1)), lineWidth: 2)
            }
            .background(.black)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if initialShift == nil { initialShift = octaveShift }
                    octaveShift = layout.shift(at: value.location.x, initial: value.startLocation.x,
                                               shift: initialShift ?? octaveShift, typing: typing)
                }
                .onEnded { _ in initialShift = nil })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Keyboard Range")
        .accessibilityValue("C\(octaveShift + 4)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: octaveShift = min(4, octaveShift + 1)
            case .decrement: octaveShift = max(-5, octaveShift - 1)
            @unknown default: break
            }
        }
        .help("Click to jump or drag the blue range to change octaves")
    }
}
