import Combine
import SwiftUI

typealias MIDIActivityStream = PassthroughSubject<MIDIInputMessage.Action, Never>

struct MIDIActivitySignal: Equatable, Sendable {
    let action: MIDIInputMessage.Action
    var channel: UInt8?
    var time = ContinuousClock.now

    var text: String {
        let prefix = channel.map { "\(Int($0) + 1) " } ?? ""
        let payload: String
        switch action {
        case let .note(key, value):
            payload = MIDINote.name(Int(key)) + (value == 0 ? " off" : " \(value)")
        case .pedal(let held): payload = held ? "CC64 on" : "CC64 off"
        case .modulation(let value): payload = "CC1 \(value)"
        case .pitchBend(let value): payload = "PB \(value)"
        case let .controller(kind, value): payload = "CC\(kind.rawValue) \(value)"
        case .reset: payload = "All off"
        case .resetControllers: payload = "CC reset"
        }
        return prefix + payload
    }
}

// Playback activity follows the active track's event positions, including loop projections.
// This is not a monitor of an external output port.
struct MIDIActivityTimeline: Sendable {
    private struct Event: Sendable {
        let tick: Int
        let action: MIDIInputMessage.Action
    }
    private let events: [Event]

    init(_ track: MIDITrack) {
        guard !track.muted else { events = []; return }
        var points = [Event]()
        for point in track.playbackControls {
            let action: MIDIInputMessage.Action = point.kind == .bend
                ? .pitchBend(point.value) : .controller(point.kind, point.value)
            points.append(Event(tick: point.tick, action: action))
        }
        for note in track.playbackNotes {
            points.append(Event(tick: note.startTick, action: .note(UInt8(note.pitch), UInt8(note.velocity))))
        }
        events = points.sorted { $0.tick < $1.tick }
    }

    func latest(after previous: Int, through tick: Int) -> MIDIInputMessage.Action? {
        var lower = 0
        var upper = events.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if events[mid].tick <= tick { lower = mid + 1 }
            else { upper = mid }
        }
        guard lower > 0 else { return nil }
        let last = events[lower - 1]
        // On a backward seek, never flash an event from before the new position.
        guard last.tick > previous || (previous > tick && last.tick == tick) else { return nil }
        return last.action
    }
}

struct MIDIActivityDisplay: View {
    let input: MIDIInput
    let piano: MIDIActivityStream
    let preview: MIDIActivityStream
    let track: MIDITrack
    let tick: Int
    let playing: Bool

    @State private var received: MIDIActivitySignal?
    @State private var synth: MIDIActivitySignal?
    @State private var timeline: MIDIActivityTimeline?
    @State private var cursor = 0

    var body: some View {
        VStack(spacing: 0) {
            ActivityLine(label: "IN", title: "MIDI input · channel, message and value",
                         tint: .mint, signal: received)
            ActivityLine(label: "SYN", title: "Live instrument, preview and active track events",
                         tint: .orange, signal: synth)
        }
        .frame(width: 90, height: 32)
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 4))
        .onReceive(input.events) { event in
            if case let .message(origin, action) = event {
                received = MIDIActivitySignal(action: action, channel: origin.channel)
            }
        }
        .onReceive(piano) { synth = MIDIActivitySignal(action: $0) }
        .onReceive(preview) { synth = MIDIActivitySignal(action: $0) }
        .task(id: playing ? track : nil) {
            timeline = nil
            guard playing else { return }
            let start = tick
            cursor = tick
            let index = await Task.detached(priority: .utility) { [track] in MIDIActivityTimeline(track) }.value
            guard !Task.isCancelled else { return }
            timeline = index
            if let action = index.latest(after: start - 1, through: cursor) {
                synth = MIDIActivitySignal(action: action)
            }
        }
        .onChange(of: tick) { previous, current in
            guard playing else { return }
            cursor = current
            if let action = timeline?.latest(after: previous, through: current) {
                synth = MIDIActivitySignal(action: action)
            }
        }
    }

    private struct ActivityLine: View {
        let label: String
        let title: String
        let tint: Color
        let signal: MIDIActivitySignal?
        @State private var flashing = false
        @State private var idle = true

        var body: some View {
            HStack(spacing: 3) {
                Circle().fill(flashing ? tint : .white.opacity(0.18)).frame(width: 4, height: 4)
                Text(label).font(.system(size: 8, weight: .bold)).foregroundStyle(tint)
                    .frame(width: 17, alignment: .leading)
                Text(signal?.text ?? "Idle")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.78)
                    .foregroundStyle(.white.opacity(idle ? 0.5 : 0.95))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 3).frame(height: 14)
            .help(title + "\n" + (signal?.text ?? "Idle"))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(signal?.text ?? "Idle")
            .task(id: signal?.time) {
                guard let signal else { return }
                flashing = true
                idle = false
                do {
                    try await Task.sleep(until: signal.time.advanced(by: .milliseconds(175)), clock: .continuous)
                    flashing = false
                    try await Task.sleep(until: signal.time.advanced(by: .seconds(2)), clock: .continuous)
                    idle = true
                } catch { return }
            }
        }
    }
}
