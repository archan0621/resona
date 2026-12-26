import Combine
import SwiftUI

struct MixerView: View {
    @Binding var song: MIDIComposition
    @ObservedObject var transport: MIDITransport
    let piano: MIDILivePiano
    let preview: MIDILivePiano
    @State private var monitored = [UUID: StereoPeak]()
    @State private var output = StereoPeak()
    let editing: (Bool) -> Void
    let activate: (Int) -> Void
    let openEQ: (EQTarget) -> Void
    let close: () -> Void
    @State private var filter = Filter.all
    @State private var audioFocus: UUID?

    // Separate engines run on different clocks. Display the largest observed peak per side.
    private func combinedPeak(_ id: UUID?) -> StereoPeak {
        var result = id.map { transport.levels.tracks[$0] ?? StereoPeak() } ?? transport.levels.master
        result.combine(id.map { monitored[$0] ?? StereoPeak() } ?? output)
        return result
    }

    private enum Filter: String, CaseIterable { case all = "All", instruments = "Instruments", audio = "Audio" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.plain).help("Close Mixer (X)")
                Text("Mixer").fontWeight(.semibold)
                Spacer()
                Picker("Channels", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 200)
                Spacer()
                MixerSnapshotBar(song: $song)
                Divider().frame(height: 14)
                Button("Clear Solo") {
                    var next = song
                    for i in next.tracks.indices { next.tracks[i].solo = false }
                    for i in next.stems.indices { next.stems[i].solo = false }
                    song = next
                }.disabled(!song.soloing)
            }
            .font(.caption).controlSize(.small).padding(.horizontal, 10).frame(height: 29)
            .background(.white.opacity(0.07))
            Divider()
            HStack(spacing: 0) {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        if filter != .audio {
                            ForEach($song.tracks) { $part in
                                let index = song.tracks.firstIndex { $0.id == part.id } ?? 0
                                MixerStrip(title: part.title, number: index + 1, icon: "pianokeys", color: part.trackColor?.color ?? .mint,
                                           active: audioFocus == nil && song.active == index,
                                           eq: $part.equalizer, openEQ: { openEQ(.track(part.id)) },
                                           volume: $part.volume, pan: $part.pan, muted: $part.muted, solo: $part.solo,
                                           peak: combinedPeak(part.id), editing: editing) {
                                    audioFocus = nil
                                    activate(index)
                                }
                            }
                        }
                        if filter != .instruments {
                            ForEach($song.stems) { $stem in
                                let index = song.stems.firstIndex { $0.id == stem.id } ?? 0
                                MixerStrip(title: stem.name, number: song.tracks.count + index + 1, icon: "waveform",
                                           color: stem.trackColor?.color ?? .cyan, active: audioFocus == stem.id,
                                           eq: $stem.equalizer, openEQ: { openEQ(.track(stem.id)) },
                                           volume: $stem.volume, pan: $stem.pan, muted: $stem.muted, solo: $stem.solo,
                                           peak: transport.levels.tracks[stem.id] ?? StereoPeak(), editing: editing) {
                                    audioFocus = stem.id
                                }
                            }
                        }
                        if filter == .audio && song.stems.isEmpty {
                            Text("Import Audio Files…    ⇧⌘I").foregroundStyle(.secondary).padding()
                        }
                    }.padding(.leading, 6)
                }
                Divider()
                MixerStrip(title: "Stereo Out", number: nil, icon: "speaker.wave.2.fill", color: .orange, active: false,
                           eq: $song.outputEQ, openEQ: { openEQ(.output) },
                           volume: $song.outputVolume, pan: nil, muted: nil, solo: nil,
                           peak: combinedPeak(nil), editing: editing, select: {})
            }
            .font(.system(size: 10, weight: .medium))
        }
        .background(Color(white: 0.105))
        .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in
            var next = [UUID: StereoPeak]()
            var master = StereoPeak()
            for source in [piano, preview] {
                source.levels.update()
                for (id, peak) in source.levels.tracks { next[id, default: StereoPeak()].combine(peak) }
                master.combine(source.levels.master)
            }
            if monitored != next { monitored = next }
            if output != master { output = master }
        }
        .onChange(of: song.current.id) { audioFocus = nil }
        .onChange(of: song.stems.count) { audioFocus = nil }
    }
}

private struct MixerStrip: View {
    let title: String
    let number: Int?
    let icon: String
    let color: Color
    let active: Bool
    @Binding var eq: ChannelEQ?
    let openEQ: () -> Void
    @Binding var volume: Float
    let pan: Binding<Float>?
    let muted: Binding<Bool>?
    let solo: Binding<Bool>?
    let peak: StereoPeak
    let editing: (Bool) -> Void
    let select: () -> Void
    @State private var panStart: Float?
    @State private var holding: Float = 0
    @State private var dragging = false
    private var current: Float { max(peak.left, peak.right) }

    var body: some View {
        VStack(spacing: 5) {
            ProcessingMenu(title: title, strip: number.map { "Ch \($0)" } ?? "Output",
                           icon: icon, color: color, eq: $eq)
            HStack(spacing: 3) {
                ChannelEQSlot(title: title, value: $eq, open: openEQ)
                ChannelEffectsSlot(title: title, eq: $eq, editing: editing)
            }
            Group {
                if let pan { knob(pan) }
                else { Image(systemName: "hifispeaker.2.fill").font(.title3).foregroundStyle(.secondary) }
            }.frame(height: 31)
            HStack(spacing: 2) {
                Text(db(volume)).frame(maxWidth: .infinity)
                Button(db(holding)) { holding = current }
                    .buttonStyle(.plain).foregroundStyle(holding >= 1 ? .red : .green)
                    .help("Peak level in dBFS · Click to clear")
                    .frame(maxWidth: .infinity)
            }
            .monospacedDigit().frame(height: 16).background(.black.opacity(0.48), in: RoundedRectangle(cornerRadius: 3))
            HStack(spacing: 4) {
                fader
                meter
            }.padding(.horizontal, 5)
            HStack(spacing: 3) {
                if let muted, let solo {
                    Toggle("M", isOn: muted).tint(.blue).help("Mute \(title)")
                    Toggle("S", isOn: solo).tint(.yellow).help("Solo \(title)")
                } else {
                    Button("0 dB") { volume = 1 }.help("Reset output gain")
                }
            }.toggleStyle(.button).controlSize(.small).frame(height: 20)
            Text(title).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity).frame(height: 21)
                .background(color.opacity(active ? 0.47 : 0.19), in: RoundedRectangle(cornerRadius: 3))
                .help(title)
        }
        .padding(6).frame(width: 91)
        .background(Color(white: active ? 0.27 : 0.18))
        .overlay(alignment: .trailing) { Divider() }
        .overlay(alignment: .bottom) { color.frame(height: 3) }
        .onTapGesture(perform: select)
        .onChange(of: current) { holding = max(holding, current) }
        .onDisappear {
            if dragging || panStart != nil { editing(false) }
        }
    }

    private func db(_ gain: Float) -> String {
        gain > 0.0001 ? String(format: "%.1f", 20 * log10(gain)) : "−∞"
    }

    private func knob(_ pan: Binding<Float>) -> some View {
        let value = pan.wrappedValue
        let label = abs(value) < 0.01 ? "C" : String(format: "%+.0f", value * 100)
        return ZStack {
            Circle().stroke(.black.opacity(0.55), lineWidth: 2)
            Circle().fill(LinearGradient(colors: [Color(white: 0.41), Color(white: 0.15)], startPoint: .top, endPoint: .bottom))
            Capsule().fill(color).frame(width: 2, height: 6).offset(y: -12)
                .rotationEffect(.degrees(Double(value) * 140))
            Text(label).font(.system(size: 9, weight: .semibold)).monospacedDigit()
        }
        .frame(width: 30, height: 30)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { event in
            if panStart == nil { panStart = value; editing(true) }
            let delta = Float(event.translation.width - event.translation.height) / 90
            pan.wrappedValue = min(1, max(-1, (panStart ?? value) + delta))
        }.onEnded { _ in panStart = nil; editing(false) })
        .onTapGesture(count: 2) { pan.wrappedValue = 0 }
        .help("Pan · Drag to adjust · Double-click to center")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) Pan").accessibilityValue(label)
        .accessibilityAdjustableAction { direction in
            pan.wrappedValue = min(1, max(-1, value + (direction == .increment ? 0.05 : -0.05)))
        }
    }

    private var fader: some View {
        GeometryReader { proxy in
            let travel = max(1, proxy.size.height - 18)
            ZStack(alignment: .topLeading) {
                Capsule().fill(.black.opacity(0.78)).frame(width: 5, height: travel).offset(x: 11, y: 9)
                ForEach([0, 6, 12, 24, 48], id: \.self) { db in
                    Text(db == 0 ? "0" : "−\(db)").font(.system(size: 8)).foregroundStyle(.secondary)
                        .offset(x: 28, y: 4 + travel * (1 - pow(10, -Double(db) / 60)))
                }
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(colors: [.gray, .white, .gray], startPoint: .top, endPoint: .bottom))
                    .frame(width: 25, height: 18)
                    .overlay(Rectangle().fill(.black).frame(height: 2))
                    .shadow(radius: 2, y: 2)
                    .offset(x: 1, y: travel * (1 - cbrt(Double(volume))))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { event in
                if !dragging { dragging = true; editing(true) }
                let value = max(0, min(1, 1 - (event.location.y - 9) / travel))
                volume = Float(value * value * value)
            }.onEnded { _ in dragging = false; editing(false) })
            .onTapGesture(count: 2) { volume = 1 }
        }
        .help("Volume · Drag up or down · Double-click for 0 dB")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) Volume").accessibilityValue(db(volume) + " dB")
        .accessibilityAdjustableAction { direction in
            volume = min(1, max(0, volume + (direction == .increment ? 0.02 : -0.02)))
        }
    }

    private var meter: some View {
        HStack(spacing: 2) {
            ForEach(0..<2, id: \.self) { channel in
                let level = channel == 0 ? peak.left : peak.right
                LinearGradient(stops: [
                    .init(color: .green, location: 0), .init(color: .green, location: 0.68),
                    .init(color: .yellow, location: 0.88), .init(color: .red, location: 1)
                ], startPoint: .bottom, endPoint: .top)
                .mask(alignment: .bottom) {
                    Rectangle().scaleEffect(x: 1, y: min(1, cbrt(Double(level))), anchor: .bottom)
                }
                .background(.black.opacity(0.7))
            }
        }.frame(width: 16).padding(.vertical, 9)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) Level")
        .accessibilityValue("L \(db(peak.left)) R \(db(peak.right)) dBFS")
    }
}

/// Presets travel between projects and windows. Channel routing and levels stay in the song.
@MainActor
final class ChannelPresetLibrary: ObservableObject {
    struct Entry: Codable, Identifiable, Equatable {
        let id: UUID
        let name: String
        let processing: ChannelEQ
    }

    private struct Archive: Codable {
        var version = 1
        let entries: [Entry]
    }

    enum Failure: LocalizedError {
        case invalidName, duplicate, invalid, tooLarge, unreadable
        var errorDescription: String? {
            switch self {
            case .invalidName: "Use a single line of 1–64 characters."
            case .duplicate: "That name is in use. Choose another name."
            case .invalid: "The channel settings are invalid."
            case .tooLarge: "The preset library is full. Remove a preset to free space."
            case .unreadable: "Could not read the channel preset library. The existing file has been preserved."
            }
        }
    }

    static let shared = ChannelPresetLibrary(file: URL.applicationSupportDirectory
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.archan.resona", isDirectory: true)
        .appendingPathComponent("ChannelPresets.plist"))
    private static let maxBytes = 32 * 1024 * 1024
    private let file: URL
    @Published private(set) var entries = [Entry]()
    @Published private(set) var clipboard: ChannelEQ?
    private(set) var loadError: String?

    init(file: URL) {
        self.file = file
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let size, size <= Self.maxBytes else { throw Failure.unreadable }
            let archive = try PropertyListDecoder().decode(Archive.self, from: Data(contentsOf: file))
            let list = archive.entries
            guard archive.version == 1, list.count <= 128, Set(list.map(\.id)).count == list.count,
                  Set(list.map { Self.key($0.name) }).count == list.count,
                  list.allSatisfy({ Self.name($0.name) == $0.name && $0.processing.valid }) else {
                throw Failure.unreadable
            }
            entries = list
        } catch {
            loadError = Failure.unreadable.localizedDescription
        }
    }

    private static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func name(_ text: String) -> String? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard (1...64).contains(clean.count), clean.utf8.count <= 512,
              clean.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        return clean
    }

    func matching(_ text: String) -> Entry? {
        guard let name = Self.name(text) else { return nil }
        let key = Self.key(name)
        return entries.first { Self.key($0.name) == key }
    }

    func copy(_ eq: ChannelEQ?) {
        guard eq?.valid != false else { return }
        clipboard = eq ?? ChannelEQ()
    }

    func save(_ eq: ChannelEQ?, name text: String, replacing id: UUID? = nil) throws {
        guard let name = Self.name(text) else { throw Failure.invalidName }
        guard eq?.valid != false else { throw Failure.invalid }
        guard matching(name)?.id == id else { throw Failure.duplicate }
        var next = entries.filter { $0.id != id }
        next.append(Entry(id: id ?? UUID(), name: name, processing: eq ?? ChannelEQ()))
        next.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        try commit(next)
    }

    func remove(_ entry: Entry) throws {
        guard entries.contains(entry) else { return }
        try commit(entries.filter { $0.id != entry.id })
    }

    private func commit(_ next: [Entry]) throws {
        guard loadError == nil else { throw Failure.unreadable }
        guard next.count <= 128 else { throw Failure.tooLarge }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(Archive(entries: next))
        guard data.count <= Self.maxBytes else { throw Failure.tooLarge }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        entries = next
    }
}

private struct ProcessingMenu: View {
    let title: String
    let strip: String
    let icon: String
    let color: Color
    @Binding var eq: ChannelEQ?
    @ObservedObject private var library = ChannelPresetLibrary.shared
    @State private var naming = false
    @State private var name = ""
    @State private var removing: ChannelPresetLibrary.Entry?
    @State private var errorMessage: String?

    private func apply(_ processing: ChannelEQ) {
        eq = processing == ChannelEQ() ? nil : processing
    }

    var body: some View {
        Menu {
            Button("Copy Processing") { library.copy(eq) }
            Button("Paste Processing") {
                if let clipboard = library.clipboard { apply(clipboard) }
            }.disabled(library.clipboard == nil)
            Button("Reset Processing") { eq = nil }.disabled(eq == nil)
            Divider()
            Button("Save Preset…") {
                if let issue = library.loadError { errorMessage = issue }
                else { name = ""; naming = true }
            }
            if !library.entries.isEmpty {
                Menu("Apply Preset") {
                    ForEach(library.entries) { entry in
                        Button(entry.name) { apply(entry.processing) }
                    }
                }
                Menu("Delete Preset") {
                    ForEach(library.entries) { entry in
                        Button(entry.name) { removing = entry }
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: icon).foregroundStyle(color)
                Text(strip).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8))
            }
            .frame(maxWidth: .infinity).frame(height: 17)
            .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 4))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .accessibilityLabel("\(title) Processing Presets")
        .help("Save, copy or apply EQ, delay, reverb and insert settings")
        .sheet(isPresented: $naming) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Save Processing Preset").font(.headline)
                Text("Save EQ, delay, reverb and the Audio Unit insert from \(title).")
                    .lineLimit(3).foregroundStyle(.secondary)
                TextField("Preset name", text: $name)
                let existing = library.matching(name)
                if let existing {
                    Text("This will replace “\(existing.name)” in all projects’ preset menus.")
                        .foregroundStyle(.orange)
                } else {
                    Text("Use 1–64 characters. Levels and pan stay on the channel.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { naming = false }.keyboardShortcut(.cancelAction)
                    Button(existing == nil ? "Save" : "Replace") {
                        do {
                            try library.save(eq, name: name, replacing: existing?.id)
                            naming = false
                        } catch {
                            naming = false
                            errorMessage = error.localizedDescription
                        }
                    }.keyboardShortcut(.defaultAction).disabled(ChannelPresetLibrary.name(name) == nil)
                }
            }.frame(width: 356).padding(20)
        }
        .alert("Delete Processing Preset?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { entry in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                do { try library.remove(entry) }
                catch { errorMessage = error.localizedDescription }
            }
        } message: { entry in
            Text("Delete “\(entry.name)” from the library? Channels already using these settings will keep them.")
        }
        .alert("Processing Presets", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK") {} } message: { Text(errorMessage ?? "") }
    }
}

private protocol SnapshotChannel: Identifiable where ID == UUID {
    var volume: Float { get set }
    var pan: Float { get set }
    var muted: Bool { get set }
    var solo: Bool { get set }
    var equalizer: ChannelEQ? { get set }
}

extension MIDITrack: SnapshotChannel {}
extension AudioStem: SnapshotChannel {}

/// Capture just the routing-independent strip controls. Notes, clips and instruments
/// can change between recalls, including moving a track or inserting another one.
struct MixerSnapshot {
    private struct Strip: Equatable {
        let volume: Float
        let pan: Float
        let muted: Bool
        let solo: Bool
        let eq: ChannelEQ?

        init(_ channel: some SnapshotChannel) {
            volume = channel.volume
            pan = channel.pan
            muted = channel.muted
            solo = channel.solo
            eq = channel.equalizer
        }

        func apply(to channel: inout some SnapshotChannel) {
            channel.volume = volume
            channel.pan = pan
            channel.muted = muted
            channel.solo = solo
            channel.equalizer = eq
        }
    }

    private var channels = [UUID: Strip]()
    private let outputVolume: Float
    private let outputEQ: ChannelEQ?

    init(_ song: MIDIComposition) {
        outputVolume = song.outputVolume
        outputEQ = song.outputEQ
        for track in song.tracks { channels[track.id] = Strip(track) }
        for stem in song.stems { channels[stem.id] = Strip(stem) }
    }

    func matches(_ song: MIDIComposition) -> Bool {
        outputVolume == song.outputVolume && outputEQ == song.outputEQ &&
            song.tracks.allSatisfy { matches($0) } && song.stems.allSatisfy { matches($0) }
    }

    private func matches(_ channel: some SnapshotChannel) -> Bool {
        guard let saved = channels[channel.id] else { return true }
        return saved == Strip(channel)
    }

    func recalling(in song: MIDIComposition) -> MIDIComposition {
        var next = song
        for (i, track) in song.tracks.enumerated() where !matches(track) {
            channels[track.id]?.apply(to: &next.tracks[i])
        }
        for (i, stem) in song.stems.enumerated() where !matches(stem) {
            channels[stem.id]?.apply(to: &next.stems[i])
        }
        next.outputVolume = outputVolume
        next.outputEQ = outputEQ
        return next
    }
}

private struct MixerSnapshotBar: View {
    @Binding var song: MIDIComposition
    @Environment(\.undoManager) private var undo
    @State private var slots: [Slot: MixerSnapshot] = [:]

    private enum Slot: String, CaseIterable { case a = "A", b = "B" }

    var body: some View {
        HStack(spacing: 4) {
            Text("Mix").foregroundStyle(.secondary)
            ForEach(Slot.allCases, id: \.self) { slot in
                button(slot)
            }
            Menu {
                ForEach(Slot.allCases, id: \.self) { slot in
                    Button("Store Current Mix in \(slot.rawValue)") { slots[slot] = MixerSnapshot(song) }
                }
                Divider()
                ForEach(Slot.allCases, id: \.self) { slot in
                    Button("Clear Mix \(slot.rawValue)") { slots[slot] = nil }
                        .disabled(slots[slot] == nil)
                }
                Divider()
                Text("Snapshots last until the mixer closes.")
            } label: {
                Image(systemName: "chevron.down").frame(width: 15)
            }
            .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Manage Mix Snapshots")
            .help("Update or clear A and B. Snapshots last until the mixer closes.")
        }
    }

    private func button(_ slot: Slot) -> some View {
        let name = slot.rawValue
        let snapshot = slots[slot]
        let active = snapshot?.matches(song) == true
        return Button {
            if let snapshot {
                guard !snapshot.matches(song) else { return }
                // One assignment registers one workspace undo across all affected strips.
                song = snapshot.recalling(in: song)
                undo?.setActionName("Recall Mix \(name)")
            } else {
                slots[slot] = MixerSnapshot(song)
            }
        } label: {
            Text(name).fontWeight(.semibold)
                .foregroundStyle(active ? Color.black : Color.primary)
                .frame(width: 27, height: 19)
                .background(active ? Color.mint : Color.white.opacity(snapshot == nil ? 0.04 : 0.18),
                            in: RoundedRectangle(cornerRadius: 4))
                .overlay {
                    if snapshot == nil {
                        RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary, style: StrokeStyle(dash: [3]))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mix Snapshot \(name)")
        .accessibilityValue(snapshot == nil ? "Empty" : (active ? "Current" : "Saved"))
        .help(snapshot == nil
              ? "Store the current mix in \(name) until the mixer closes."
              : "Recall mix \(name), including levels, pan, mute, solo, effects and output. New channels stay unchanged.")
    }
}
