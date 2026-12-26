import SwiftUI

struct NoteSelectionRule {
    enum Action: String, CaseIterable {
        case replace = "Replace", add = "Add", keep = "Intersect", remove = "Subtract"
    }

    enum Timing: String, CaseIterable {
        case any = "Any start", bar = "Bar starts", beat = "On beats", between = "Between beats"
    }

    enum Mute: String, CaseIterable {
        case any = "Any", muted = "Muted notes", unmuted = "Unmuted notes", region = "In muted regions"
    }

    struct Bounds {
        var low: String
        var high: String
        let limit: ClosedRange<Int>

        init(_ limit: ClosedRange<Int>) {
            low = String(limit.lowerBound)
            high = String(limit.upperBound)
            self.limit = limit
        }

        var values: ClosedRange<Int>? {
            guard let first = Int(low), let last = Int(high), first <= last,
                  limit.contains(first), limit.contains(last) else { return nil }
            return first...last
        }
    }

    var pitch = Bounds(0...127)
    var velocity = Bounds(1...127)
    var length: Bounds
    var bars: Bounds
    var pitchClass: Int?
    var timing = Timing.any
    var mute = Mute.any
    var action = Action.replace

    init(song: MIDIComposition) {
        bars = Bounds(1...song.bars)
        length = Bounds(1...song.endTick)
    }

    struct Result {
        let matches: Int
        let ids: Set<UUID>
    }

    func result(in song: MIDIComposition, selected: Set<UUID>) -> Result? {
        guard let pitch = pitch.values, let velocity = velocity.values,
              let length = length.values, let bars = bars.values else { return nil }
        let meter = song.meter
        let starts = meter.tick(atBar: bars.lowerBound - 1)..<meter.tick(atBar: bars.upperBound)
        let track = song.current
        var matches = Set<UUID>()
        var ids = Set<UUID>()
        // Linked repeats share one source. Match each editable event exactly once.
        for note in track.notes {
            if action != .replace && selected.contains(note.id) { ids.insert(note.id) }
            guard starts.contains(note.startTick), pitch.contains(note.pitch),
                  velocity.contains(note.velocity), length.contains(note.durationTicks),
                  pitchClass == nil || pitchClass == note.pitch % 12 else { continue }
            switch mute {
            case .any: break
            case .muted: guard note.isMuted else { continue }
            case .unmuted: guard !note.isMuted else { continue }
            case .region:
                var original = note
                original.isMuted = false
                guard track.isSilenced(original) else { continue }
            }
            if timing != .any {
                let offset = note.startTick - meter.tick(atBar: meter.bar(at: note.startTick))
                let onBeat = offset.isMultiple(of: meter.at(note.startTick).beatTicks)
                if timing == .bar && offset != 0 || timing == .beat && !onBeat || timing == .between && onBeat {
                    continue
                }
            }
            matches.insert(note.id)
        }
        switch action {
        case .replace: ids = matches
        case .add: ids.formUnion(matches)
        case .keep: ids.formIntersection(matches)
        case .remove: ids.subtract(matches)
        }
        return Result(matches: matches.count, ids: ids)
    }
}

struct MIDISelectNotes: View {
    let song: MIDIComposition
    let selected: Set<UUID>
    let apply: (Set<UUID>) -> Void
    @State private var rule: NoteSelectionRule
    @Environment(\.dismiss) private var dismiss

    init(song: MIDIComposition, selected: Set<UUID>, apply: @escaping (Set<UUID>) -> Void) {
        self.song = song
        self.selected = selected
        self.apply = apply
        _rule = State(initialValue: NoteSelectionRule(song: song))
    }

    var body: some View {
        let result = rule.result(in: song, selected: selected)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Select Notes by Condition").font(.title2.bold())
                Spacer()
                Button("Reset") { rule = NoteSelectionRule(song: song) }
            }
            Text(song.current.title + "  ·  Active track only  ·  Loop sources counted once")
                .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Picker("Selection", selection: $rule.action) {
                ForEach(NoteSelectionRule.Action.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Divider()
            limits("Pitch", $rule.pitch) {
                if let range = rule.pitch.values {
                    Text(MIDINote.name(range.lowerBound) + " – " + MIDINote.name(range.upperBound))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("Pitch class", selection: $rule.pitchClass) {
                    Text("All").tag(nil as Int?)
                    ForEach(0..<12) { index in
                        Text(String(MIDINote.name(index + 60).dropLast())).tag(Optional(index))
                    }
                }.labelsHidden().frame(width: 82).accessibilityLabel("Pitch class")
            }
            limits("Velocity", $rule.velocity) { Text("1 – 127").foregroundStyle(.secondary) }
            limits("Length", $rule.length) {
                Menu("Ticks · 480 per quarter") {
                    ForEach([60, 120, 240, 480, 960, 1920], id: \.self) { ticks in
                        Button("1/\(1920 / ticks)   ·   \(ticks) ticks") {
                            rule.length.low = String(ticks)
                            rule.length.high = String(ticks)
                        }.disabled(!rule.length.limit.contains(ticks))
                    }
                }.fixedSize().accessibilityLabel("Exact note length")
            }
            limits("Start bars", $rule.bars) {
                Picker("Timing", selection: $rule.timing) {
                    ForEach(NoteSelectionRule.Timing.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().accessibilityLabel("Timing")
            }
            Picker("Mute", selection: $rule.mute) {
                ForEach(NoteSelectionRule.Mute.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Divider()
            HStack {
                if let result {
                    Text("\(result.matches) matching  ·  \(result.ids.count) selected after applying")
                        .foregroundStyle(.mint).monospacedDigit()
                } else {
                    Text("Check the highlighted ranges.").foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard let result else { return }
                    dismiss()
                    apply(result.ids)
                }.disabled(result == nil).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 548)
        .environment(\.colorScheme, .dark).tint(.mint)
    }

    private func limits<Content: View>(_ title: String, _ values: Binding<NoteSelectionRule.Bounds>,
                                       @ViewBuilder details: () -> Content) -> some View {
        let allowed = values.wrappedValue.limit
        return HStack(spacing: 7) {
            Text(title).frame(width: 78, alignment: .leading)
            field(title + " minimum", values.low, allowed)
            Text("to").foregroundStyle(.secondary)
            field(title + " maximum", values.high, allowed)
            Spacer(minLength: 0)
            if values.wrappedValue.values == nil {
                Text("\(allowed.lowerBound) – \(allowed.upperBound), low to high")
                    .font(.caption).foregroundStyle(.orange)
            } else { details() }
        }
    }

    private func field(_ label: String, _ text: Binding<String>, _ limit: ClosedRange<Int>) -> some View {
        HStack(spacing: 3) {
            TextField(label, text: text).labelsHidden().accessibilityLabel(label)
                .multilineTextAlignment(.trailing).monospacedDigit().frame(width: 78)
            Stepper(label, value: Binding(
                get: { min(limit.upperBound, max(limit.lowerBound, Int(text.wrappedValue) ?? limit.lowerBound)) },
                set: { text.wrappedValue = String($0) }
            ), in: limit).labelsHidden().controlSize(.small)
        }
    }
}
