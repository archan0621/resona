import SwiftUI

/// IDs refer to the editable source, never a generated loop iteration.
struct TrackEvent: Identifiable, Equatable {
    enum ID: Hashable {
        case note(UUID)
        case control(Int, MIDIControlPoint.Kind)
    }
    let id: ID
    var tick: Int
    var value: Int
    var pitch: Int?
    var length: Int?
    var muted = false

    var lane: MIDILaneParameter {
        guard case let .control(_, kind) = id else { return .velocity }
        return MIDILaneParameter.allCases.first { $0.controller == kind } ?? .velocity
    }
    var title: String { pitch.map(MIDINote.name) ?? lane.shortName }

    static func events(_ track: MIDITrack) -> [Self] {
        let notes = track.notes.map {
            Self(id: .note($0.id), tick: $0.startTick, value: $0.velocity, pitch: $0.pitch,
                 length: $0.durationTicks, muted: $0.isMuted)
        }
        let controls = track.controls.map { Self(id: .control($0.tick, $0.kind), tick: $0.tick, value: $0.value) }
        return (notes + controls).sorted {
            if $0.tick != $1.tick { return $0.tick < $1.tick }
            return ($0.pitch ?? 128) < ($1.pitch ?? 128)
        }
    }

    enum Invalid: String, LocalizedError {
        case range = "Keep the event inside the project and use a valid MIDI value."
        case collision = "There’s already a controller value at that tick."
        case loop = "Edit the original loop. Keep its events inside the source section."
        case missing = "This event is no longer available."
        var errorDescription: String? { rawValue }
    }

    func apply(to source: MIDITrack, limit: Int, delete: Bool = false) throws -> MIDITrack {
        var track = source
        func checkLoop(_ old: Int, end: Int) throws {
            for region in source.loopedRegions {
                let inside = region.ticks.contains(old)
                if inside != region.ticks.contains(tick) || (inside && end > region.sourceEnd) {
                    throw Invalid.loop
                }
            }
        }
        switch id {
        case .note(let uuid):
            guard let i = track.notes.firstIndex(where: { $0.id == uuid }) else { throw Invalid.missing }
            if delete { track.notes.remove(at: i); return track }
            guard tick >= 0, tick < limit, let length, length > 0, length <= limit - tick,
                  let pitch, (0...127).contains(pitch), (1...127).contains(value) else { throw Invalid.range }
            var note = track.notes[i]
            if tick != note.startTick || length != note.durationTicks {
                try checkLoop(note.startTick, end: tick + length)
            }
            note.startTick = tick
            note.durationTicks = length
            note.pitch = pitch
            note.velocity = value
            note.isMuted = muted
            track.notes[i] = note
        case .control(let old, let kind):
            var points = track.controls
            guard let i = points.firstIndex(where: { $0.tick == old && $0.kind == kind }) else { throw Invalid.missing }
            points.remove(at: i)
            if !delete {
                guard tick >= 0, tick <= limit, kind.range.contains(value) else { throw Invalid.range }
                if tick != old { try checkLoop(old, end: tick + 1) }
                guard !points.contains(where: { $0.tick == tick && $0.kind == kind }) else { throw Invalid.collision }
                points.append(.init(tick: tick, kind: kind, value: value))
            }
            track.controls = points
        }
        return track
    }
}

struct MIDIEventListView: View {
    @State private var song: MIDIComposition
    let selected: Set<UUID>
    let apply: (MIDIComposition, MIDITrack) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var current: TrackEvent.ID?
    @State private var lane: MIDILaneParameter?
    @State private var selectedOnly = false
    @State private var edit: TrackEvent?
    @State private var track: MIDITrack
    @State private var rows: [TrackEvent]

    init(song: MIDIComposition, selected: Set<UUID>, apply: @escaping (MIDIComposition, MIDITrack) -> Void) {
        _song = State(initialValue: song)
        self.selected = selected
        self.apply = apply
        _track = State(initialValue: song.current)
        _rows = State(initialValue: TrackEvent.events(song.current))
    }

    private var filtered: [TrackEvent] {
        rows.filter { event in
            if let lane, lane != event.lane { return false }
            if !selectedOnly { return true }
            if case let .note(id) = event.id { return selected.contains(id) }
            return false
        }
    }

    var body: some View {
        let items = filtered
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MIDI Event List").font(.title2.bold())
                Text(track.title).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text("\(items.count) events").monospacedDigit()
            }
            HStack {
                Picker("Show", selection: $lane) {
                    Text("All events").tag(nil as MIDILaneParameter?)
                    ForEach(MIDILaneParameter.allCases, id: \.self) { parameter in
                        Text(parameter == .velocity ? "Notes" : parameter.rawValue).tag(Optional(parameter))
                    }
                }.frame(width: 235)
                Toggle("Selected notes only", isOn: $selectedOnly)
                    .disabled(!selectedOnly && selected.isEmpty)
                Spacer()
                Text("480 ticks per quarter").font(.caption).foregroundStyle(.secondary)
            }
            Table(items, selection: $current) {
                TableColumn("Position") { Text(song.meter.position($0.tick)) }
                TableColumn("Tick") { Text(String($0.tick)) }
                TableColumn("Event") { Text($0.title).foregroundStyle(.mint) }
                TableColumn("Value") { Text(String($0.value)) }
                TableColumn("Length") { Text($0.length.map { String($0) } ?? "—") }
                TableColumn("Muted") { Text($0.muted ? "Yes" : "") }
            }
            .monospacedDigit()
            .contextMenu(forSelectionType: TrackEvent.ID.self) { ids in
                Button("Edit Event…") { edit = items.first { ids.contains($0.id) } }
            } primaryAction: { ids in edit = items.first { ids.contains($0.id) } }
            .overlay { if items.isEmpty { Text("No matching events").foregroundStyle(.secondary) } }
            if track.accompaniment != nil {
                Text("Editing notes converts this accompaniment to independent MIDI.").foregroundStyle(.orange)
            } else if !track.loopedRegions.isEmpty {
                Text("Editing a source event changes every linked repeat.").foregroundStyle(.secondary)
            }
            HStack {
                Button("Edit Event…") { edit = items.first { $0.id == current } }
                    .disabled(!items.contains { $0.id == current })
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply(song, track); dismiss() }
                    .disabled(track == song.current).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 680, height: 490)
        .sheet(item: $edit) { event in
            EventEdit(event: event, track: track, limit: song.endTick) { changed, id in
                track = changed
                rows = TrackEvent.events(changed)
                current = id
            }
        }
    }
}

private struct EventEdit: View {
    let event: TrackEvent
    let track: MIDITrack
    let limit: Int
    let save: (MIDITrack, TrackEvent.ID?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var tick = ""
    @State private var value = ""
    @State private var pitch = ""
    @State private var length = ""
    @State private var muted = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit " + event.title).font(.title2.bold())
            Form {
                TextField("Start tick", text: $tick)
                if event.pitch != nil {
                    TextField("Pitch (0–127)", text: $pitch)
                    TextField("Duration in ticks", text: $length)
                    Toggle("Mute note", isOn: $muted)
                }
                let range = event.lane.controller?.range ?? 1...127
                TextField("Value (\(range.lowerBound)…\(range.upperBound))", text: $value)
            }
            if let message { Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Delete", role: .destructive) { commit(delete: true) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") { commit(delete: false) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 370)
        .onAppear {
            tick = String(event.tick)
            value = String(event.value)
            pitch = event.pitch.map { String($0) } ?? ""
            length = event.length.map { String($0) } ?? ""
            muted = event.muted
        }
    }

    private func commit(delete: Bool) {
        var edited = event
        edited.tick = Int(tick) ?? -1
        edited.value = Int(value) ?? Int.min
        edited.pitch = Int(pitch)
        edited.length = Int(length)
        edited.muted = muted
        do {
            let result = try edited.apply(to: track, limit: limit, delete: delete)
            var id = event.id
            if case let .control(_, kind) = id { id = .control(edited.tick, kind) }
            save(result, delete ? nil : id)
            dismiss()
        } catch { message = error.localizedDescription }
    }
}
