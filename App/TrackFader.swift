import Combine
import SwiftUI

private struct TrackHeaderControlKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var trackHeaderControlFocused: Bool? {
        get { self[TrackHeaderControlKey.self] }
        set { self[TrackHeaderControlKey.self] = newValue }
    }
}

struct TrackFader: View {
    @Binding private var volume: Float
    private let readPeak: () -> StereoPeak
    private let editing: (Bool) -> Void

    // Read the editor's snapshots without draining audio taps or refreshing entire headers.
    private static let ticks = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()
    @State private var live = StereoPeak()
    @State private var dragOffset: CGFloat?
    @GestureState private var dragging = false
    @FocusState private var focused: Bool

    init(volume: Binding<Float>, peak: @autoclosure @escaping () -> StereoPeak, editing: @escaping (Bool) -> Void) {
        _volume = volume
        readPeak = peak
        self.editing = editing
    }

    static func peak(for id: UUID, transport: MIDITransport,
                     piano: MIDILivePiano? = nil, preview: MIDILivePiano? = nil) -> StereoPeak {
        var result = transport.levels.tracks[id] ?? StereoPeak()
        if let monitor = piano?.levels.tracks[id] { result.combine(monitor) }
        if let audition = preview?.levels.tracks[id] { result.combine(audition) }
        return result
    }

    private var label: String { ControlBarMeter.db(volume) + " dB" }

    var body: some View {
        GeometryReader { geometry in
            let travel = max(1, geometry.size.width - 14)
            let offset = travel * CGFloat(ControlBarMeter.position(for: volume))
            ZStack(alignment: .leading) {
                Capsule().fill(Color(white: 0.065))
                    .overlay {
                        VStack(spacing: 1) {
                            channel(live.left)
                            channel(live.right)
                        }
                        .clipShape(Capsule())
                        .padding(2)
                    }
                    .overlay(Capsule().strokeBorder(.black.opacity(0.6), lineWidth: 1))
                    .frame(height: 11)
                Circle()
                    .fill(LinearGradient(colors: [Color(white: 0.76), Color(white: 0.46)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(Circle().strokeBorder(.black.opacity(0.85), lineWidth: 1))
                    .shadow(color: .black.opacity(0.7), radius: 1, y: 1)
                    .frame(width: 14, height: 14)
                    .offset(x: offset)
            }
            .frame(height: 18)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { event in
                    if dragOffset == nil {
                        focused = true
                        let distance = event.startLocation.x - offset - 7
                        dragOffset = abs(distance) <= 7 ? distance : 0
                        editing(true)
                    }
                    let position = (event.location.x - 7 - (dragOffset ?? 0)) / travel
                    let next = ControlBarMeter.volume(at: Float(position))
                    if next != volume { volume = next }
                }
                .onEnded { _ in finishDrag() })
            .onTapGesture(count: 2) {
                focused = true
                set(1)
            }
            .onTapGesture(coordinateSpace: .local) { point in
                focused = true
                if abs(point.x - offset - 7) > 7 {
                    set(ControlBarMeter.volume(at: Float((point.x - 7) / travel)))
                }
            }
        }
        .frame(minWidth: 32, maxWidth: .infinity)
        .frame(height: 18)
        .focusable()
        .focused($focused)
        .focusedValue(\.trackHeaderControlFocused, true)
        .focusEffectDisabled()
        .overlay(Capsule().strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 1).allowsHitTesting(false))
        .onReceive(Self.ticks) { _ in
            let next = readPeak()
            if live != next { live = next }
        }
        .onChange(of: dragging) { if !dragging { finishDrag() } }
        .onDisappear { finishDrag() }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .downArrow, .upArrow, .return]) { key in
            guard key.modifiers.intersection([.option, .control, .command]).isEmpty else { return .ignored }
            if key.key == .return { set(1) }
            else { step(up: key.key == .rightArrow || key.key == .upArrow, fine: key.modifiers.contains(.shift)) }
            return .handled
        }
        .help("Volume · \(label)\nDrag or use arrow keys · Shift for fine steps\nDouble-click or press Return for 0 dB")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Track volume")
        .accessibilityValue(label)
        .accessibilityAdjustableAction { direction in step(up: direction == .increment) }
        .accessibilityAction(named: "Reset to 0 dB") { set(1) }
    }

    private func channel(_ peak: Float) -> some View {
        LinearGradient(stops: [
            .init(color: .green, location: 0.72),
            .init(color: .yellow, location: 0.92),
            .init(color: .orange, location: 1)
        ], startPoint: .leading, endPoint: .trailing)
        .mask(alignment: .leading) {
            Rectangle().scaleEffect(x: ControlBarMeter.fraction(peak), y: 1, anchor: .leading)
        }
    }

    private func step(up: Bool, fine: Bool = false) {
        let amount: Float = fine ? 0.1 : 1
        guard volume >= 0.001 else {
            set(up ? 0.001 : 0)
            return
        }
        let db = 20 * log10(volume)
        let next = db + (up ? amount : -amount)
        set(next < -60.001 ? 0 : pow(10, min(0, max(-60, next)) / 20))
    }

    private func set(_ next: Float) {
        guard dragOffset == nil, volume != next else { return }
        editing(true)
        volume = next
        editing(false)
    }

    private func finishDrag() {
        guard dragOffset != nil else { return }
        dragOffset = nil
        editing(false)
    }
}
