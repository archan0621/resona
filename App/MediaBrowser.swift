import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct BrowserMediaItem: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case folder, audio, midi }
    let url: URL
    let kind: Kind
    let size: Int?
    var id: URL { url }
    var name: String { url.lastPathComponent }

    static func fileKind(_ url: URL) -> Kind? {
        guard url.isFileURL else { return nil }
        if ["mid", "midi"].contains(url.pathExtension.lowercased()) { return .midi }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .midi) { return .midi }
        return type.conforms(to: .audio) ? .audio : nil
    }

    static func contents(_ directory: URL) throws -> [Self] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isPackageKey,
                                         .isSymbolicLinkKey, .fileSizeKey]
        let urls = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        var items = [Self]()
        for url in urls {
            try Task.checkCancellation()
            guard let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink != true else { continue }
            if info.isDirectory == true, info.isPackage != true {
                items.append(Self(url: url, kind: .folder, size: nil))
            } else if info.isRegularFile == true, let kind = fileKind(url) {
                items.append(Self(url: url, kind: kind, size: info.fileSize))
            }
        }
        return items.sorted { lhs, rhs in
            if (lhs.kind == .folder) != (rhs.kind == .folder) { return lhs.kind == .folder }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { name.localizedStandardContains(String($0)) }
    }
}

private final class BrowserFolder: Sendable {
    let url: URL
    private let scoped: Bool

    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }

    static func bookmark(_ url: URL) -> Data? {
        try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
    }

    static func resolve(_ data: Data) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutMounting, .withoutUI],
                        relativeTo: nil, bookmarkDataIsStale: &stale)
    }
}

struct MediaBrowser: View {
    let playbackActive: Bool
    let importFile: (URL) -> Void
    let close: () -> Void

    nonisolated static func isMIDI(_ url: URL) -> Bool { BrowserMediaItem.fileKind(url) == .midi }

    @AppStorage("editor.media.folder") private var bookmark = Data()
    @State private var root: BrowserFolder?
    @State private var path = [URL]()
    @State private var entries = [BrowserMediaItem]()
    @State private var selected: BrowserMediaItem?
    @State private var search = ""
    @State private var loading = false
    @State private var request = UUID()
    @State private var failure: String?
    @State private var player: AVAudioPlayer?
    @State private var elapsed = 0.0
    @State private var volume = Float(0.55)

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Files", systemImage: "folder").font(.headline)
                Spacer()
                Button("Open Folder…", action: chooseFolder).controlSize(.small)
                Button { stop(); close() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).help("Close browser")
            }.padding(10)
            Divider()
            if let directory = path.last {
                navigation(directory)
                Divider()
                files
                Divider()
                if let selected { footer(selected) }
            } else {
                Spacer()
                Image(systemName: "folder.badge.plus").font(.largeTitle)
                Text("Choose a folder to browse audio and MIDI files.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).padding()
                Spacer()
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true).padding(10)
            }
        }
        .background(Color.black.opacity(0.15))
        .onAppear {
            if root == nil, !bookmark.isEmpty {
                if let url = BrowserFolder.resolve(bookmark) { openRoot(url) }
                else { failure = "Folder unavailable. Choose it again." }
            }
        }
        .onChange(of: playbackActive) { _, active in if active { stop() } }
        .onDisappear { stop() }
        .task(id: request) { await reload() }
        .task(id: player.map(ObjectIdentifier.init)) {
            guard let player else { return }
            while player.isPlaying {
                elapsed = player.currentTime
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            if self.player === player { stop() }
        }
    }

    private func navigation(_ directory: URL) -> some View {
        VStack(spacing: 8) {
            HStack {
                Button { navigate(Array(path.dropLast())) } label: { Image(systemName: "chevron.left") }
                    .disabled(path.count <= 1).help("Parent folder")
                Menu {
                    ForEach(path.indices, id: \.self) { index in
                        Button(path[index].lastPathComponent) { navigate(Array(path.prefix(index + 1))) }
                    }
                } label: { Text(directory.lastPathComponent).lineLimit(1) }
                .menuStyle(.borderlessButton).help(directory.path)
                Button { navigate(path) } label: { Image(systemName: "arrow.clockwise") }.help("Refresh")
            }.buttonStyle(.plain)
            TextField("Search this folder", text: $search)
                .textFieldStyle(.roundedBorder)
                .onChange(of: search) { _, text in
                    if selected?.matches(text) == false { stop(); selected = nil }
                }
        }.padding(9)
    }

    private var files: some View {
        let matches = search.isEmpty ? entries : entries.filter { $0.matches(search) }
        return ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(matches) { item in
                    Button {
                        if item.kind == .folder { navigate(path + [item.url]) }
                        else { stop(); failure = nil; selected = item }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: item.kind == .folder ? "folder.fill" :
                                    (item.kind == .midi ? "pianokeys" : "waveform"))
                                .foregroundStyle(item.kind == .folder ? Color.blue : (item.kind == .midi ? .mint : .cyan))
                                .frame(width: 16)
                            Text(item.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 2)
                            if item.kind == .folder { Image(systemName: "chevron.right").font(.caption2) }
                        }
                        .padding(6)
                        .background(Color.accentColor.opacity(selected == item ? 0.36 : 0),
                                    in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).help(item.name)
                }
            }.padding(5)
        }
        .id(path.last)
        .overlay {
            if loading { ProgressView().controlSize(.small) }
            else if matches.isEmpty {
                Text(search.isEmpty ? "No audio or MIDI files" : "No matches").foregroundStyle(.secondary)
            }
        }
    }

    private func footer(_ item: BrowserMediaItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            HStack {
                Text(item.url.pathExtension.uppercased())
                if let size = item.size { Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
            }.font(.caption).foregroundStyle(.secondary)
            if item.kind == .audio {
                HStack {
                    Button(action: { audition(item) }) {
                        Image(systemName: player == nil ? "play.fill" : "stop.fill").frame(width: 14)
                    }.help(player == nil ? "Preview audio" : "Stop preview")
                    Slider(value: $volume, in: 0...1).accessibilityLabel("Preview volume")
                        .onChange(of: volume) { _, level in player?.volume = level }
                    Text(player == nil ? "Preview" : String(format: "%.1f s", elapsed)).font(.caption).monospacedDigit()
                }
                if let player { ProgressView(value: min(elapsed, player.duration), total: max(0.01, player.duration)) }
            }
            if playbackActive { Text("Stop playback or wait for the current task.").font(.caption).foregroundStyle(.secondary) }
            Button {
                stop()
                let url = BrowserFolder.bookmark(item.url).flatMap(BrowserFolder.resolve) ?? item.url
                importFile(url)
            } label: {
                Text(item.kind == .midi ? "Import MIDI" : "Import Audio").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent)
        }.padding(10).disabled(playbackActive)
    }

    private func chooseFolder() {
        stop()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Browse"
        panel.directoryURL = path.last
        if panel.runModal() == .OK, let url = panel.url { openRoot(url) }
    }

    private func openRoot(_ url: URL) {
        root = BrowserFolder(url)
        bookmark = BrowserFolder.bookmark(url) ?? Data()
        navigate([url])
    }

    private func navigate(_ next: [URL]) {
        stop()
        search = ""
        selected = nil
        entries = []
        path = next
        failure = nil
        loading = true
        request = UUID()
    }

    private func reload() async {
        guard let root, let directory = path.last else { return }
        let job = Task.detached(priority: .userInitiated) {
            try withExtendedLifetime(root) { try BrowserMediaItem.contents(directory) }
        }
        do {
            let result = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            guard !Task.isCancelled else { return }
            entries = result
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
        loading = false
    }

    private func audition(_ item: BrowserMediaItem) {
        if player != nil { stop(); return }
        guard !playbackActive, item.kind == .audio else { return }
        failure = nil
        do {
            let audio = try AVAudioPlayer(contentsOf: item.url)
            audio.volume = volume
            guard audio.play() else { failure = "Cannot play this audio file."; return }
            player = audio
        } catch { failure = error.localizedDescription }
    }

    private func stop() {
        player?.stop()
        player = nil
        elapsed = 0
    }
}
