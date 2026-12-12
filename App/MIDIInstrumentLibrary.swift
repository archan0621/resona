import AudioToolbox
import SwiftUI

struct MIDIInstrument: Identifiable, Hashable, Sendable {
    let program: UInt8
    let drums: Bool
    let bank: UInt8
    let name: String

    var id: Int { Self.identifier(program, drums, bank) }
    private static func identifier(_ program: UInt8, _ drums: Bool, _ bank: UInt8) -> Int {
        (drums ? 65536 : 0) + Int(bank) * 256 + Int(program)
    }

    static let soundBank = URL(fileURLWithPath:
        "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
    static let families = ["Piano", "Chromatic", "Organ", "Guitar", "Bass", "Strings",
                           "Ensemble", "Brass", "Reed", "Pipe", "Synth Lead", "Synth Pad",
                           "Synth FX", "World", "Percussion", "Sound FX", "Drums"]
    var family: String { Self.families[drums ? 16 : Int(program) / 8] }
    var symbol: String {
        if drums { return "music.quarternote.3" }
        switch program / 8 {
        case 0, 2: return "pianokeys"
        case 3, 4: return "guitars"
        case 10...12: return "waveform"
        default: return "music.note"
        }
    }

    static let catalog: [MIDIInstrument] = {
        var array: Unmanaged<CFArray>?
        guard CopyInstrumentInfoFromSoundBank(soundBank as CFURL, &array) == noErr,
              let entries = array?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return entries.compactMap { row -> MIDIInstrument? in
            guard let msb = row["MSB"] as? Int, let bank = row["LSB"] as? UInt8,
                  let program = row["program"] as? UInt8, program < 128,
                  let raw = row["name"] as? String else { return nil }
            let drums = msb == 120
            let alias = MIDITrack.voices.first { $0.0 == program }?.1
            var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if drums { name = program == 0 ? "Drum Kit" : name + " Kit" }
            else if bank == 0 { name = alias ?? name }
            else { name += " · V\(bank)" }
            return MIDIInstrument(program: program, drums: drums, bank: bank, name: name)
        }.sorted { $0.id < $1.id }
    }()

    private static let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    static func lookup(_ program: UInt8, drums: Bool, bank: UInt8) -> MIDIInstrument? {
        byID[identifier(program, drums, bank)]
    }

    func apply(to part: inout MIDITrack) {
        part.program = program
        part.drums = drums
        part.variation = bank == 0 ? nil : bank
    }
}

struct MIDIInstrumentLibrary: View {
    let part: MIDITrack
    let choose: (MIDIInstrument) -> Void
    let dismiss: () -> Void
    @FocusState private var searching: Bool
    @State private var search = ""
    @State private var family = "All"
    @AppStorage("resona.midi.favorites") private var favorites = ""

    private var starred: Set<Int> {
        Set(favorites.split(separator: ",").compactMap { Int($0) })
    }

    private var matches: [MIDIInstrument] {
        let ids = starred
        return MIDIInstrument.catalog.filter { voice in
            let familyMatches = family == "All" || voice.family == family ||
                (family == "Favorites" && ids.contains(voice.id))
            return familyMatches && (search.isEmpty ||
                (voice.family + " " + voice.name).localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Library").font(.headline)
                Spacer()
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel("Close Library")
            }
            .padding(12)
            Label(part.instrument, systemImage: part.voice?.symbol ?? "music.note")
                .font(.callout.bold()).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12).background(.white.opacity(0.06))
            TextField("Search instruments", text: $search)
                .focused($searching)
                .textFieldStyle(.roundedBorder).padding(10)
            Picker("Instrument Family", selection: $family) {
                ForEach(["All", "Favorites"] + MIDIInstrument.families, id: \.self) { category in
                    Text(category).tag(category)
                }
            }
            .labelsHidden().padding(.horizontal, 10).padding(.bottom, 8)
            Divider()
            let results = matches
            let ids = starred
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(results) { voice in
                            HStack(spacing: 6) {
                                Button {
                                    searching = false
                                    choose(voice)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: voice.symbol).frame(width: 17)
                                        Text(voice.name).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .frame(height: 27)
                                    .contentShape(Rectangle())
                                }
                                .accessibilityLabel(voice.name)
                                Button {
                                    var updated = starred
                                    if !updated.insert(voice.id).inserted { updated.remove(voice.id) }
                                    favorites = updated.sorted().map(String.init).joined(separator: ",")
                                } label: {
                                    Image(systemName: ids.contains(voice.id) ? "star.fill" : "star")
                                        .foregroundStyle(ids.contains(voice.id) ? Color.yellow : .secondary)
                                }
                                .accessibilityLabel("Favorite " + voice.name)
                                .accessibilityValue(ids.contains(voice.id) ? "On" : "Off")
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 10)
                            .background(part.voice == voice ? Color.blue.opacity(0.62) : Color.clear)
                            .id(voice.id)
                        }
                    }
                }
                .onAppear { if let id = part.voice?.id { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: part.id) { _, _ in
                    if let id = part.voice?.id { proxy.scrollTo(id, anchor: .center) }
                }
                .overlay {
                    if results.isEmpty { Text("No instruments found").foregroundStyle(.secondary) }
                }
            }
            Divider()
            Text("\(results.count) instruments").font(.caption).foregroundStyle(.secondary).padding(8)
        }
        .font(.callout)
        .frame(width: 218)
        .background(Color(white: 0.15))
        .environment(\.colorScheme, .dark)
    }
}
