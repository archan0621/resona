import CryptoKit
import SwiftUI

/// Local pre-save copies are keyed by document location. Audio and banks remain linked.
struct ProjectHistory {
    struct Entry: Identifiable {
        let id: URL
        let date: Date
        let size: Int
    }

    let root: URL
    static let local = ProjectHistory(root: URL.applicationSupportDirectory
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.archan.resona", isDirectory: true)
        .appendingPathComponent("Previous Saves", isDirectory: true))

    func directory(_ file: URL) -> URL {
        let key = SHA256.hash(data: Data(file.standardizedFileURL.path.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(key, isDirectory: true)
    }

    func entries(for file: URL) throws -> [Entry] {
        let folder = directory(file)
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return [] }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)).compactMap { url -> Entry? in
            guard url.pathExtension == "resona", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true, info.isSymbolicLink != true,
                  let date = info.contentModificationDate else { return nil }
            return Entry(id: url, date: date, size: info.fileSize ?? 0)
        }.sorted { $0.date > $1.date }
    }

    func archive(_ bytes: Data, for file: URL) throws {
        let folder = directory(file)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = try entries(for: file)
        if let first = existing.first, first.size == bytes.count,
           (try? Data(contentsOf: first.id)) == bytes { return }
        let destination = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("resona")
        try bytes.write(to: destination, options: .atomic)
        // Rotate only copies generated in this document's history directory.
        for entry in existing.dropFirst(9) { try? FileManager.default.removeItem(at: entry.id) }
    }
}

struct PreviousSavesSheet: View {
    let file: URL
    let openCopy: (MIDIComposition) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var entries = [ProjectHistory.Entry]()
    @State private var selection: URL?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Previous Saves").font(.title2.bold())
            Text(file.lastPathComponent).font(.headline).lineLimit(1)
            Text("The last ten revisions saved at this location on this Mac. Audio files and sound banks remain linked.").foregroundStyle(.secondary)
            List(entries, selection: $selection) { entry in
                HStack {
                    Text(entry.date.formatted(date: .abbreviated, time: .standard)).monospacedDigit()
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
                        .foregroundStyle(.secondary)
                }.tag(entry.id)
            }
            .overlay { if entries.isEmpty && error == nil { Text("Save a change to keep the preceding version here.") } }
            if let error { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open as Copy") {
                    guard let selection else { return }
                    do {
                        let song = try MIDIProject.read(Data(contentsOf: selection)).composition
                        dismiss()
                        openCopy(song)
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(selection == nil)
            }
        }.padding(20).frame(width: 510, height: 382)
        .onAppear {
            do {
                entries = try ProjectHistory.local.entries(for: file)
                selection = entries.first?.id
            } catch { self.error = error.localizedDescription }
        }
    }
}
