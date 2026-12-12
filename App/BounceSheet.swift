import SwiftUI

struct BounceRequest: Identifiable {
    enum Scope: String, CaseIterable {
        case project = "Entire project"
        case cycle = "Cycle"
        case selection = "Time selection"
        case regions = "Selected regions"
        case marker = "Selected marker"
        case custom = "Custom bars"
    }

    struct Choice {
        var scope: Scope
        var first: String
        var last: String
        var includeTail = true
        var tail: Bool { scope == .project && includeTail }
    }

    struct Plan {
        let range: Range<Int>?
        let tail: Bool
        let frames: Int64
        let warning: String?
    }

    let id = UUID()
    let song: MIDIComposition
    let title: String
    let mastering: Bool
    private let spans: [Scope: Range<Int>]
    let initial: Choice

    init(song: MIDIComposition, title: String, cycle: Range<Int>?, selection: Range<Int>?,
         regions: Range<Int>?, marker: Range<Int>?, mastering: Bool) {
        self.song = song
        self.title = title
        self.mastering = mastering
        let candidates: [(Scope, Range<Int>?)] = [
            (.cycle, cycle), (.selection, selection), (.regions, regions), (.marker, marker)
        ]
        let project = 0..<song.endTick
        var spans = [Scope: Range<Int>]()
        for (key, span) in candidates {
            if let span = span?.clamped(to: project), !span.isEmpty { spans[key] = span }
        }
        self.spans = spans
        let scope = candidates.first { spans[$0.0] != nil }?.0 ?? .project
        let seed = spans[scope] ?? project
        initial = Choice(scope: scope, first: String(song.meter.bar(at: seed.lowerBound) + 1),
                         last: String(song.meter.bars(covering: seed.upperBound)))
    }

    var scopes: [Scope] {
        Scope.allCases.filter { $0 == .project || $0 == .custom || spans[$0] != nil }
    }

    func plan(_ choice: Choice) throws -> Plan {
        let range: Range<Int>?
        switch choice.scope {
        case .project: range = nil
        case .custom:
            guard let start = Int(choice.first), let end = Int(choice.last),
                  start >= 1, end >= start, end <= song.bars else { throw InvalidRange(bars: song.bars) }
            range = song.meter.tick(atBar: start - 1)..<song.meter.tick(atBar: end)
        default:
            guard let span = spans[choice.scope] else { throw InvalidRange(bars: song.bars) }
            range = span
        }
        let frames = try MIDITransport.bounceFrameCount(song, range: range, tail: choice.tail)
        var warning: String?
        if mastering && frames < 22_050 {
            warning = "Choose at least half a second of audio for Auto Master."
        } else if mastering && frames > 24_000_000 {
            warning = "Auto Master accepts up to 24 million frames (about 9:04). Choose a shorter range."
        }
        return Plan(range: range, tail: choice.tail, frames: frames, warning: warning)
    }

    private struct InvalidRange: LocalizedError {
        let bars: Int
        var errorDescription: String? { "Choose bars from 1 to \(bars), with the last bar at or after the first." }
    }
}

struct BounceSheet: View {
    let request: BounceRequest
    let apply: (Range<Int>?, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choice: BounceRequest.Choice
    private let mint = Color(red: 0.35, green: 0.88, blue: 0.75)

    init(request: BounceRequest, apply: @escaping (Range<Int>?, Bool) -> Void) {
        self.request = request
        self.apply = apply
        _choice = State(initialValue: request.initial)
    }

    var body: some View {
        let action = request.mastering ? "Send to Auto Master" : "Export WAV"
        let result = Result { try request.plan(choice) }
        let plan = try? result.get()
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: request.mastering ? "waveform.path" : "square.and.arrow.up")
                    .font(.title).foregroundStyle(mint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(action).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(request.title).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
            }
            Picker("Range", selection: $choice.scope) {
                ForEach(request.scopes, id: \.self) { scope in Text(scope.rawValue).tag(scope) }
            }
            if choice.scope == .custom {
                HStack {
                    barField("First bar", value: $choice.first)
                    Spacer()
                    barField("Last bar", value: $choice.last)
                }
            }
            switch result {
            case .success(let value):
                summary(value)
            case .failure(let error):
                warning(error.localizedDescription)
                    .frame(minHeight: 62, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 7) {
                if choice.scope == .project {
                    Toggle("Include one second for release tails", isOn: $choice.includeTail)
                        .toggleStyle(.checkbox)
                }
                Text("All audible tracks · Stereo · 44.1 kHz · No metronome")
                    .font(.callout).foregroundStyle(.secondary)
                if let message = plan?.warning { warning(message) }
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action) {
                    guard let plan, plan.warning == nil else { return }
                    dismiss()
                    apply(plan.range, plan.tail)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plan == nil || plan?.warning != nil)
            }
        }
        .padding(22)
        .frame(width: 482, alignment: .leading)
        .background(Color(red: 0.085, green: 0.103, blue: 0.13))
        .environment(\.colorScheme, .dark)
        .tint(mint)
    }

    private func warning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func barField(_ label: String, value: Binding<String>) -> some View {
        HStack(spacing: 5) {
            Text(label)
            TextField(label, text: value).labelsHidden().frame(width: 58)
                .monospacedDigit().multilineTextAlignment(.trailing).accessibilityLabel(label)
            Stepper(label, value: Binding(
                get: { max(1, min(request.song.bars, Int(value.wrappedValue) ?? 1)) },
                set: { value.wrappedValue = String($0) }
            ), in: 1...request.song.bars).labelsHidden()
        }
    }

    private func summary(_ plan: BounceRequest.Plan) -> some View {
        let song = request.song
        let ticks = plan.range ?? 0..<song.endTick
        let millis = (plan.frames * 1000 + 22_050) / 44_100
        let duration = String(format: "%lld:%02lld.%03lld", millis / 60_000, millis / 1000 % 60, millis % 1000)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(song.meter.position(ticks.lowerBound))
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Text(song.meter.position(ticks.upperBound))
                Spacer()
                Text(duration).font(.headline.monospacedDigit()).foregroundStyle(mint)
                    .accessibilityLabel("Duration \(duration)")
            }.monospacedDigit()
            GeometryReader { proxy in
                let unit = proxy.size.width / CGFloat(song.endTick)
                let width = max(2, CGFloat(ticks.count) * unit)
                Capsule().fill(.white.opacity(0.12))
                Capsule().fill(mint).frame(width: width)
                    .offset(x: min(proxy.size.width - width, CGFloat(ticks.lowerBound) * unit))
            }
            .frame(height: 6).accessibilityHidden(true)
        }
        .padding(14)
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 9))
    }
}
