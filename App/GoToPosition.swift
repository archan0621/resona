import SwiftUI

struct GoToPosition {
    enum Mode: String, CaseIterable { case musical = "Bar & Beat", time = "Time", marker = "Marker" }

    var bar: String
    var beat: String
    var offset: String
    var elapsed: String
    var marker: Int?

    init(song: MIDIComposition, tick: Int) {
        let tick = max(0, min(song.endTick - 1, tick))
        let index = song.meter.bar(at: tick)
        let local = tick - song.meter.tick(atBar: index)
        let unit = song.meter.at(tick).beatTicks
        bar = String(index + 1)
        beat = String(local / unit + 1)
        offset = String(local % unit)
        elapsed = Self.clock(song.tempoMap.seconds(at: Double(tick)))
        marker = song.markerRange(at: tick)?.lowerBound ?? song.markers.first?.tick
    }

    enum Failure: LocalizedError {
        case bar(Int), beat(Int), offset(Int), time, duration(String), missing

        var errorDescription: String? {
            switch self {
            case .bar(let last): "Choose a bar from 1 to \(last)."
            case .beat(let last): "This bar allows beats 1 through \(last)."
            case .offset(let last): "Use a tick offset from 0 to \(last) within this beat."
            case .time: "Enter seconds, m:ss or h:mm:ss with up to six decimal places."
            case .duration(let end): "Choose a time before the project ends at \(end)."
            case .missing: "Choose a marker in this project."
            }
        }
    }

    func resolve(_ mode: Mode, in song: MIDIComposition) throws -> Int {
        switch mode {
        case .musical:
            guard let number = Self.integer(bar), (1...song.bars).contains(number) else {
                throw Failure.bar(song.bars)
            }
            let range = song.meter.range(ofBar: number - 1)
            let unit = song.meter.at(range.lowerBound).beatTicks
            // A signature change may close a bar midway through its last beat.
            let beats = (range.count + unit - 1) / unit
            guard let index = Self.integer(beat), (1...beats).contains(index) else {
                throw Failure.beat(beats)
            }
            let start = range.lowerBound + (index - 1) * unit
            let length = min(unit, range.upperBound - start)
            guard let ticks = Self.integer(offset), (0..<length).contains(ticks) else {
                throw Failure.offset(length - 1)
            }
            return start + ticks
        case .time:
            let seconds = try Self.parseTime(elapsed)
            let duration = song.tempoMap.seconds(at: Double(song.endTick))
            guard seconds < duration else { throw Failure.duration(Self.clock(duration)) }
            return min(song.endTick - 1, Int(song.tempoMap.tick(at: seconds).rounded()))
        case .marker:
            guard let marker, (0..<song.endTick).contains(marker),
                  song.markers.contains(where: { $0.tick == marker }) else { throw Failure.missing }
            return marker
        }
    }

    private static func integer(_ string: String) -> Int? {
        guard string.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(string)
    }

    private static func parseTime(_ value: String) throws -> Double {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count) else { throw Failure.time }
        let fields = pieces[0].split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(fields.count) else { throw Failure.time }
        var seconds = 0.0
        for (i, field) in fields.enumerated() {
            guard let number = integer(String(field)), i == 0 || number < 60 else { throw Failure.time }
            seconds = seconds * 60 + Double(number)
        }
        if pieces.count == 2 {
            let digits = pieces[1]
            guard (1...6).contains(digits.count), let fraction = integer(String(digits)) else { throw Failure.time }
            seconds += Double(fraction) / pow(10.0, Double(digits.count))
        }
        return seconds
    }

    // Microsecond precision keeps a displayed time reversible even at 999 BPM.
    static func clock(_ seconds: Double) -> String {
        let us = Int((seconds * 1_000_000).rounded())
        let whole = us / 1_000_000
        let minutes = whole / 60
        let prefix = minutes >= 60 ? String(format: "%d:%02d", minutes / 60, minutes % 60) : String(minutes)
        var text = String(format: "%@:%02d.%06d", prefix, whole % 60, us % 1_000_000)
        for _ in 0..<3 where text.last == "0" { text.removeLast() }
        return text
    }
}

struct GoToPositionSheet: View {
    let song: MIDIComposition
    let go: (Int) -> Void
    @State private var mode = GoToPosition.Mode.musical
    @State private var position: GoToPosition
    @Environment(\.dismiss) private var dismiss

    init(song: MIDIComposition, tick: Int, go: @escaping (Int) -> Void) {
        self.song = song
        self.go = go
        _position = State(initialValue: GoToPosition(song: song, tick: tick))
    }

    var body: some View {
        let result = Result { try position.resolve(mode, in: song) }
        let tick = try? result.get()
        VStack(alignment: .leading, spacing: 15) {
            Label("Go to Position", systemImage: "scope").font(.title2.bold())
            Picker("Position format", selection: $mode) {
                ForEach(GoToPosition.Mode.allCases, id: \.self) { choice in
                    Text(choice.rawValue).tag(choice).disabled(choice == .marker && song.markers.isEmpty)
                }
            }
            .pickerStyle(.segmented).labelsHidden()
            .onChange(of: mode) { previous, _ in
                if let value = try? position.resolve(previous, in: song) {
                    position = GoToPosition(song: song, tick: value)
                }
            }
            Group {
                switch mode {
                case .musical:
                    HStack(spacing: 12) {
                        field("Bar", $position.bar)
                        field("Beat", $position.beat)
                        field("Tick offset", $position.offset)
                    }
                case .time:
                    field("Elapsed time · m:ss.sss or seconds", $position.elapsed)
                case .marker:
                    Picker("Marker", selection: $position.marker) {
                        ForEach(song.markers.indices, id: \.self) { i in
                            let item = song.markers[i]
                            Text("\(song.meter.position(item.tick))  ·  \(item.title(index: i))")
                                .lineLimit(1).tag(Optional(item.tick))
                        }
                    }
                }
            }
            .frame(height: 50)
            Group {
                switch result {
                case .success(let value):
                    HStack {
                        Text(song.meter.position(value)).fontWeight(.semibold)
                        Spacer()
                        Text(song.meter.at(value).title)
                        Text("\(song.tempoMap.bpm(at: value)) BPM")
                        Spacer()
                        Text(GoToPosition.clock(song.tempoMap.seconds(at: Double(value))))
                    }.monospacedDigit()
                case .failure(let error):
                    Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .padding(10).background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text(song.bars == 1 ? "1 bar" : "\(song.bars) bars").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Go") {
                    guard let tick else { return }
                    dismiss()
                    go(tick)
                }
                .keyboardShortcut(.defaultAction).disabled(tick == nil)
            }
        }
        .padding(20).frame(width: 450)
    }

    private func field(_ title: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            TextField(title, text: value).textFieldStyle(.roundedBorder).monospacedDigit()
        }
    }
}
