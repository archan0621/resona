import CoreMIDI
import Combine
import Foundation

struct MIDIInputMessage: Sendable {
    let channel: UInt8
    let group: UInt8
    let action: Action

    enum Action: Sendable, Equatable {
        case note(UInt8, UInt8), pedal(Bool), reset
        case pitchBend(Int), modulation(Int), controller(MIDIControlPoint.Kind, Int), resetControllers
    }

    init?(_ message: MIDIUniversalMessage) {
        guard message.type == .channelVoice1 else { return nil }
        let voice = message.channelVoice1
        channel = voice.channel
        group = message.group
        switch voice.status {
        case .noteOn, .noteOff:
            guard voice.note.number < 128, voice.note.velocity < 128 else { return nil }
            action = .note(voice.note.number, voice.status == .noteOn ? voice.note.velocity : 0)
        case .pitchBend:
            guard voice.pitchBend < 16384 else { return nil }
            action = .pitchBend(Int(voice.pitchBend) - 8192)
        case .controlChange:
            guard voice.controlChange.data < 128 else { return nil }
            switch voice.controlChange.index {
            case 1: action = .modulation(Int(voice.controlChange.data))
            case 7, 10, 11:
                guard let kind = MIDIControlPoint.Kind(rawValue: Int(voice.controlChange.index)) else { return nil }
                action = .controller(kind, Int(voice.controlChange.data))
            case 64: action = .pedal(voice.controlChange.data >= 64)
            case 120, 123: action = .reset
            case 121: action = .resetControllers
            default: return nil
            }
        default: return nil
        }
    }

    static func decode(_ list: UnsafePointer<MIDIEventList>) -> [Self] {
        var messages = [Self]()
        withUnsafeMutablePointer(to: &messages) { storage in
            MIDIEventListForEachEvent(list, { context, _, message in
                guard let item = MIDIInputMessage(message) else { return }
                context?.assumingMemoryBound(to: [MIDIInputMessage].self).pointee.append(item)
            }, storage)
        }
        return messages
    }
}

// Merge ports, channels and the computer keyboard before driving a single sampler.
struct MIDIHeldKeys {
    struct Origin: Hashable {
        let source: MIDIEndpointRef
        var channel: UInt8 = 0
        var group: UInt8 = 0
        static let local = Origin(source: 0)
    }

    private var notes = [Origin: Set<UInt8>]()
    private var pedals = Set<Origin>()

    mutating func route(_ action: MIDIInputMessage.Action, from origin: Origin) -> [MIDITake.Event] {
        switch action {
        case let .note(pitch, velocity):
            if velocity != 0 {
                notes[origin, default: []].insert(pitch)
                return [.press(Int(pitch), Int(velocity))]
            }
            guard notes[origin]?.remove(pitch) != nil else { return [] }
            if notes[origin]?.isEmpty == true { notes.removeValue(forKey: origin) }
            return notes.values.contains { $0.contains(pitch) } ? [] : [.lift(Int(pitch))]
        case .pedal(let down):
            let previous = !pedals.isEmpty
            if down { pedals.insert(origin) } else { pedals.remove(origin) }
            return previous == !pedals.isEmpty ? [] : [.pedal(!pedals.isEmpty)]
        case .pitchBend, .modulation, .controller:
            return []
        case .resetControllers:
            return route(.pedal(false), from: origin)
        case .reset:
            var events = [MIDITake.Event]()
            for pitch in notes[origin] ?? [] { events += route(.note(pitch, 0), from: origin) }
            return events + route(.pedal(false), from: origin)
        }
    }

    mutating func release(source: MIDIEndpointRef? = nil) -> [MIDITake.Event] {
        var events = [MIDITake.Event]()
        for origin in pedals.union(notes.keys) where source == nil || source == origin.source {
            events += route(.reset, from: origin)
        }
        return events
    }
}

@MainActor
final class MIDIInput: ObservableObject {
    struct Source: Identifiable, Equatable {
        let id: MIDIEndpointRef
        let uid: Int32
        let name: String
    }

    enum Input {
        case message(MIDIHeldKeys.Origin, MIDIInputMessage.Action)
        case disconnect(MIDIEndpointRef)
    }

    let events = PassthroughSubject<Input, Never>()
    @Published private(set) var sources = [Source]()
    @Published private(set) var connected = Set<MIDIEndpointRef>()
    @Published private(set) var error: String?
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private let defaults: UserDefaults
    private let key = "resona.midi.disabledSources"
    private var disabled: Set<Int32>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        disabled = Set((defaults.array(forKey: key) as? [NSNumber] ?? []).map(\.int32Value))
    }

    func start() {
        guard client == 0 else { refresh(); return }
        let status = MIDIClientCreateWithBlock("Resona Input" as CFString, &client) { @Sendable [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        guard status == noErr else { error = "MIDI client unavailable (\(status))"; return }
        let result = MIDIInputPortCreateWithProtocol(client, "Instrument" as CFString, ._1_0, &port) {
            @Sendable [weak self] list, context in
            guard let context else { return }
            let source = MIDIEndpointRef(UInt(bitPattern: context))
            let messages = MIDIInputMessage.decode(list)
            guard !messages.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self, self.connected.contains(source) else { return }
                for message in messages {
                    let origin = MIDIHeldKeys.Origin(source: source, channel: message.channel, group: message.group)
                    self.events.send(.message(origin, message.action))
                }
            }
        }
        guard result == noErr else { stop(); error = "MIDI port unavailable (\(result))"; return }
        refresh()
    }

    func stop() {
        for source in connected { disconnect(source) }
        if port != 0 { MIDIPortDispose(port); port = 0 }
        if client != 0 { MIDIClientDispose(client); client = 0 }
        sources = []
    }

    func enable(_ source: Source, _ enabled: Bool) {
        if enabled { disabled.remove(source.uid) } else { disabled.insert(source.uid) }
        defaults.set(disabled.map { NSNumber(value: $0) }, forKey: key)
        refresh()
    }

    private func disconnect(_ id: MIDIEndpointRef) {
        connected.remove(id)
        MIDIPortDisconnectSource(port, id)
        events.send(.disconnect(id))
    }

    private func refresh() {
        guard port != 0 else { return }
        let found = (0..<MIDIGetNumberOfSources()).compactMap { index -> Source? in
            let id = MIDIGetSource(index)
            var uid: Int32 = 0
            var offline: Int32 = 0
            var name: Unmanaged<CFString>?
            guard id != 0, MIDIObjectGetIntegerProperty(id, kMIDIPropertyUniqueID, &uid) == noErr else { return nil }
            MIDIObjectGetIntegerProperty(id, kMIDIPropertyOffline, &offline)
            guard offline == 0 else { return nil }
            MIDIObjectGetStringProperty(id, kMIDIPropertyDisplayName, &name)
            return Source(id: id, uid: uid, name: name?.takeRetainedValue() as String? ?? "MIDI \(index + 1)")
        }
        if found != sources { sources = found }
        let wanted = Set(found.filter { !disabled.contains($0.uid) }.map(\.id))
        for id in connected.subtracting(wanted) { disconnect(id) }
        var failure: String?
        for id in wanted.subtracting(connected) {
            let status = MIDIPortConnectSource(port, id, UnsafeMutableRawPointer(bitPattern: UInt(id)))
            if status == noErr { connected.insert(id) }
            else { failure = "MIDI connection failed (\(status))" }
        }
        if error != failure { error = failure }
    }
}
