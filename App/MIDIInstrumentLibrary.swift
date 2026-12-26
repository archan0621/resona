import AudioToolbox
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct SoundBankSource: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let name: String
    let bookmark: Data
    let scoped: Bool

    static let extensions = ["sf2", "dls"]
    var valid: Bool {
        !name.isEmpty && name.utf8.count <= 1024 && !bookmark.isEmpty && bookmark.count <= 1_048_576
    }

    enum Failure: LocalizedError {
        case unreadable(String), missing(String), patch(String, String)
        var errorDescription: String? {
            switch self {
            case .unreadable(let name): "No playable patches in “\(name)”. Choose a SoundFont (.sf2) or DLS file."
            case .missing(let name): "Can’t open “\(name)”. Import the sound bank again and choose a patch in Library."
            case .patch(let patch, let name): "Can’t load “\(patch)” from “\(name)”. Choose another patch in Library."
            }
        }
    }

    static func open(_ url: URL) throws -> (Self, [MIDIInstrument]) {
        guard url.isFileURL, extensions.contains(url.pathExtension.lowercased()) else {
            throw Failure.unreadable(url.lastPathComponent)
        }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let scoped = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
        let link = try scoped ?? url.bookmarkData(options: .minimalBookmark)
        let source = Self(id: UUID(), name: url.lastPathComponent, bookmark: link, scoped: scoped != nil)
        return (source, try source.patches(at: url))
    }

    func resolve() throws -> URL {
        var stale = false
        var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        if scoped { options.insert(.withSecurityScope) }
        guard valid, let url = try? URL(resolvingBookmarkData: bookmark, options: options,
                                       relativeTo: nil, bookmarkDataIsStale: &stale),
              url.isFileURL, Self.extensions.contains(url.pathExtension.lowercased()) else {
            throw Failure.missing(name)
        }
        return url
    }

    func access<T>(_ body: (URL) throws -> T) throws -> T {
        let url = try resolve()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw Failure.missing(name) }
        return try body(url)
    }

    func patches() throws -> [MIDIInstrument] { try access { try patches(at: $0) } }

    private func patches(at url: URL) throws -> [MIDIInstrument] {
        var array: Unmanaged<CFArray>?
        guard CopyInstrumentInfoFromSoundBank(url as CFURL, &array) == noErr,
              let entries = array?.takeRetainedValue() as? [[String: Any]] else { throw Failure.unreadable(name) }
        var ids = Set<String>()
        let voices = entries.compactMap { row -> MIDIInstrument? in
            guard let msb = row["MSB"] as? UInt8, msb < 128,
                  let bank = row["LSB"] as? UInt8, bank < 128,
                  let program = row["program"] as? UInt8, program < 128 else { return nil }
            let text = (row["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            let patch = SoundBankPatch(source: self, msb: msb, name: text.isEmpty ? "Program \(Int(program) + 1)" : String(text.prefix(256)))
            let voice = patch.voice(program: program, drums: msb == 120, bank: bank)
            return ids.insert(voice.id).inserted ? voice : nil
        }
        guard !voices.isEmpty else { throw Failure.unreadable(name) }
        return voices
    }
}

struct SoundBankPatch: Codable, Hashable, Sendable {
    let source: SoundBankSource
    let msb: UInt8
    let name: String
    var valid: Bool { source.valid && msb < 128 && !name.isEmpty && name.count <= 256 }

    func voice(program: UInt8, drums: Bool, bank: UInt8) -> MIDIInstrument {
        MIDIInstrument(program: program, drums: drums, bank: bank, name: name, customPatch: self)
    }

    func load(_ part: MIDITrack, into sampler: AVAudioUnitSampler) throws {
        try source.access { url in
            do {
                try sampler.loadSoundBankInstrument(at: url, program: part.program, bankMSB: msb, bankLSB: part.variation ?? 0)
            } catch { throw SoundBankSource.Failure.patch(name, source.name) }
        }
    }
}

struct MIDIInstrument: Identifiable, Hashable, Sendable {
    let program: UInt8
    let drums: Bool
    let bank: UInt8
    let name: String

    var customPatch: SoundBankPatch?
    var id: String {
        if let patch = customPatch { return "\(patch.source.id).\(patch.msb).\(bank).\(program)" }
        return String(Self.identifier(program, drums, bank))
    }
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
        }.sorted { identifier($0.program, $0.drums, $0.bank) < identifier($1.program, $1.drums, $1.bank) }
    }()

    private static let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    static func lookup(_ program: UInt8, drums: Bool, bank: UInt8) -> MIDIInstrument? {
        byID[String(identifier(program, drums, bank))]
    }

    func apply(to part: inout MIDITrack) {
        part.customPatch = customPatch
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

    @AppStorage("resona.midi.soundBanks") private var bankData = Data()
    @State private var source: SoundBankSource?
    @State private var voices: [MIDIInstrument] = []
    @State private var loading = false
    @State private var failure: String?
    @State private var request = UUID()

    private var banks: [SoundBankSource] {
        (try? JSONDecoder().decode([SoundBankSource].self, from: bankData)) ?? []
    }

    private var starred: Set<String> { Set(favorites.split(separator: ",").map(String.init)) }

    private func selectBank(_ bank: SoundBankSource?, importing url: URL? = nil) {
        let token = UUID()
        request = token
        searching = false
        failure = nil
        search = ""
        family = "All"
        guard bank != nil || url != nil else {
            source = nil
            voices = []
            loading = false
            return
        }
        loading = true
        if let bank { source = bank; voices = [] }
        let previous = banks
        Task {
            defer { if request == token { loading = false } }
            do {
                let (chosen, patches) = try await Task.detached(priority: .userInitiated) {
                    if let bank { return (bank, try bank.patches()) }
                    guard let url else { throw CancellationError() }
                    if let existing = previous.first(where: { (try? $0.resolve()) == url }),
                       let patches = try? existing.patches() {
                        return (existing, patches)
                    }
                    return try SoundBankSource.open(url)
                }.value
                guard request == token else { return }
                if url != nil && !banks.contains(where: { $0.id == chosen.id }) {
                    bankData = try JSONEncoder().encode(banks + [chosen])
                }
                voices = patches
                source = chosen
            } catch {
                if request == token { failure = error.localizedDescription }
            }
        }
    }

    private func importBank() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = SoundBankSource.extensions.map { UTType(filenameExtension: $0) ?? UTType(importedAs: "com.resona." + $0) }
        panel.title = "Import Sound Bank"
        panel.message = "Choose a SoundFont (.sf2) or DLS file. Keep the original file available for playback."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectBank(nil, importing: url)
    }

    private var bankMenu: some View {
        HStack(spacing: 5) {
            Menu {
                Button("System Instruments") { selectBank(nil) }
                let saved = banks
                if let bank = part.customPatch?.source, !saved.contains(where: { $0.id == bank.id }) {
                    Button("Track · " + bank.name) { selectBank(bank) }
                }
                ForEach(saved) { bank in Button(bank.name) { selectBank(bank) } }
                Divider()
                Button("Import Sound Bank…", action: importBank)
                if let source, saved.contains(where: { $0.id == source.id }) {
                    Button("Remove from Library") {
                        if let data = try? JSONEncoder().encode(banks.filter { $0.id != source.id }) {
                            bankData = data
                            selectBank(nil)
                        }
                    }
                }
            } label: {
                Text(source?.name ?? "System Instruments").lineLimit(1).truncationMode(.middle)
            }
            .accessibilityLabel("Sound bank")
            .accessibilityValue(source?.name ?? "System Instruments")
            Button(action: importBank) { Image(systemName: "plus") }
                .accessibilityLabel("Import Sound Bank").help("Import SoundFont (.sf2) or DLS instruments")
        }
        .padding(.horizontal, 10).padding(.top, 9)
    }
    private var matches: [MIDIInstrument] {
        let ids = starred
        return (source == nil ? MIDIInstrument.catalog : voices).filter { voice in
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
            bankMenu
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10)
            }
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
                                        if voice.customPatch != nil {
                                            Text("\(voice.bank).\(voice.program)").font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(height: 27)
                                    .contentShape(Rectangle())
                                }
                                .accessibilityLabel(voice.name)
                                Button {
                                    var updated = starred
                                    if !updated.insert(voice.id).inserted { updated.remove(voice.id) }
                                    favorites = updated.sorted().joined(separator: ",")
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
                .onChange(of: part.id, initial: true) {
                    selectBank(part.customPatch?.source)
                    if let id = part.voice?.id { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: loading) {
                    if !loading, let id = part.voice?.id { proxy.scrollTo(id, anchor: .center) }
                }
                .disabled(loading)
                .overlay {
                    if loading { ProgressView() }
                    else if results.isEmpty { Text("No instruments found").foregroundStyle(.secondary) }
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
