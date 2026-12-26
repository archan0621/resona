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
    var symbol: String { appearance.symbol }

    fileprivate var appearance: (symbol: String, tint: Color) {
        if drums { return ("music.quarternote.3", .orange) }
        switch program / 8 {
        case 0: return ("pianokeys", .cyan)
        case 1: return ("bell.fill", .yellow)
        case 2: return ("pianokeys.inverse", .mint)
        case 3: return ("guitars", .orange)
        case 4: return ("guitars.fill", .pink)
        case 5: return ("tuningfork", .green)
        case 6: return ("music.note.list", .mint)
        case 7: return ("speaker.wave.2.fill", .yellow)
        case 8: return ("music.note", .orange)
        case 9: return ("wind", .cyan)
        case 10: return ("waveform", .pink)
        case 11: return ("square.stack.3d.up.fill", .purple)
        case 12: return ("waveform.path", .cyan)
        case 13: return ("globe", .green)
        case 14: return ("metronome", .orange)
        default: return ("sparkles", .purple)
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
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Sound bank")
            .accessibilityValue(source?.name ?? "System Instruments")
            .help(source?.name ?? "System Instruments")
            Button(action: importBank) { Image(systemName: "plus").frame(width: 16) }
                .accessibilityLabel("Import Sound Bank").help("Import SoundFont (.sf2) or DLS instruments")
        }
        .controlSize(.small)
    }

    private var matches: [MIDIInstrument] {
        let ids = starred
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return (source == nil ? MIDIInstrument.catalog : voices).filter { voice in
            let familyMatches = family == "All" || voice.family == family ||
                (family == "Favorites" && ids.contains(voice.id))
            return familyMatches && (query.isEmpty ||
                (voice.family + " " + voice.name).localizedCaseInsensitiveContains(query))
        }
    }

    private var header: some View {
        HStack {
            Label("Library", systemImage: "books.vertical.fill").font(.headline)
            Spacer()
            Button(action: dismiss) {
                Image(systemName: "xmark").frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Close Library").help("Close Library")
        }
        .padding(.horizontal, 10).frame(height: 34)
    }

    private func currentPatch(compact: Bool) -> some View {
        let voice = part.voice
        let tint = voice?.appearance.tint ?? .cyan
        return HStack(spacing: 8) {
            Image(systemName: voice?.symbol ?? "music.note")
                .font(compact ? .callout : .title3)
                .foregroundStyle(tint)
                .frame(width: compact ? 22 : 32, height: compact ? 22 : 32)
                .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 2) {
                Text(part.instrument).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                if !compact, let voice {
                    Text(voice.family).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .help(part.instrument)
        .padding(.horizontal, 10).frame(height: compact ? 30 : 48)
        .background(Color(white: 0.10))
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search instruments", text: $search)
                .textFieldStyle(.plain).focused($searching)
                .onExitCommand { search = ""; searching = false }
            if !search.isEmpty {
                Button { search = ""; searching = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 7).frame(height: 24)
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 5))
        .overlay {
            RoundedRectangle(cornerRadius: 5)
                .stroke(searching ? Color.accentColor : .white.opacity(0.12), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var filters: some View {
        HStack(spacing: 6) {
            Picker("Instrument Family", selection: $family) {
                Text("All Categories").tag("All")
                Text("Favorites").tag("Favorites")
                Divider()
                ForEach(MIDIInstrument.families, id: \.self) { category in
                    Text(category).tag(category)
                }
            }.labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity)
            Button { family = family == "Favorites" ? "All" : "Favorites" } label: {
                Image(systemName: family == "Favorites" ? "star.fill" : "star")
                    .foregroundStyle(family == "Favorites" ? Color.yellow : .secondary)
                    .frame(width: 16)
            }
            .accessibilityLabel("Filter favorites")
            .accessibilityValue(family == "Favorites" ? "On" : "Off")
            .help("Show favorite instruments")
        }.controlSize(.small)
    }

    private func row(_ voice: MIDIInstrument, alternate: Bool, selected: Bool, favorite: Bool) -> some View {
        HStack(spacing: 4) {
            Button {
                searching = false
                choose(voice)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: voice.symbol).frame(width: 17)
                        .foregroundStyle(selected ? Color.white : voice.appearance.tint)
                    Text(voice.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if voice.customPatch != nil {
                        Text("\(voice.bank).\(voice.program)").font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary).fixedSize()
                    }
                }
                .frame(height: 28).contentShape(Rectangle())
            }
            .accessibilityLabel(voice.name)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(voice.name + " · " + voice.family)
            Button {
                var updated = starred
                if !updated.insert(voice.id).inserted { updated.remove(voice.id) }
                favorites = updated.sorted().joined(separator: ",")
            } label: {
                Image(systemName: favorite ? "star.fill" : "star")
                    .foregroundStyle(favorite ? Color.yellow : .secondary)
                    .frame(width: 22, height: 28).contentShape(Rectangle())
            }
            .accessibilityLabel("Favorite " + voice.name)
            .accessibilityValue(favorite ? "On" : "Off")
            .help(favorite ? "Remove from Favorites" : "Add to Favorites")
        }
        .buttonStyle(.plain)
        .padding(.leading, 10).padding(.trailing, 6)
        .background(selected ? Color.blue.opacity(0.68) : Color(white: alternate ? 0.10 : 0.08))
    }

    private func resultsList(_ results: [MIDIInstrument]) -> some View {
        let ids = starred
        let active = part.voice?.id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, voice in
                        row(voice, alternate: !index.isMultiple(of: 2), selected: active == voice.id,
                            favorite: ids.contains(voice.id))
                            .id(voice.id)
                    }
                }
            }
            .onChange(of: part.id, initial: true) {
                selectBank(part.customPatch?.source)
                if let active { proxy.scrollTo(active, anchor: .center) }
            }
            .onChange(of: loading) {
                if !loading, let active { proxy.scrollTo(active, anchor: .center) }
            }
            .onChange(of: search) {
                if let first = results.first { proxy.scrollTo(first.id, anchor: .top) }
            }
            .onChange(of: family) {
                if let first = results.first { proxy.scrollTo(first.id, anchor: .top) }
            }
            .disabled(loading)
            .overlay {
                if loading { ProgressView().controlSize(.small) }
                else if results.isEmpty {
                    VStack(spacing: 6) {
                        Text("No instruments found").foregroundStyle(.secondary)
                        if family != "All" || !search.isEmpty {
                            Button("Clear Filters") { family = "All"; search = "" }.controlSize(.small)
                        }
                    }
                }
            }
        }.background(Color(white: 0.08))
    }

    var body: some View {
        let results = matches
        GeometryReader { geometry in
            let compact = geometry.size.height < 380
            VStack(spacing: 0) {
                header
                Divider()
                currentPatch(compact: compact)
                VStack(spacing: compact ? 4 : 7) {
                    bankMenu
                    if let failure {
                        Text(failure).font(.caption).foregroundStyle(.orange)
                            .lineLimit(3).help(failure)
                    }
                    searchBar
                    filters
                }
                .padding(.horizontal, 9).padding(.vertical, compact ? 5 : 9)
                Divider()
                resultsList(results)
                Divider()
                HStack {
                    Text(loading ? "Loading…" : results.count == 1 ? "1 instrument" : "\(results.count) instruments")
                    Spacer(minLength: 6)
                    if !loading && !results.isEmpty && (!search.isEmpty || family != "All") {
                        Button("Show All") { search = ""; family = "All" }
                            .buttonStyle(.plain).foregroundStyle(.primary)
                    }
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .padding(.horizontal, 10).frame(height: 25)
            }.frame(width: geometry.size.width, height: geometry.size.height)
        }
        .font(.callout)
        .frame(width: 218)
        .background(Color(white: 0.145))
        .environment(\.colorScheme, .dark)
    }
}
