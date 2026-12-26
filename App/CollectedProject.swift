import CryptoKit
import Foundation

/// Self-contained snapshot. Inside the manifest, each bookmark field holds only
/// a generated local asset name. The normal project reader never opens this file.
enum CollectedProject {
    static let manifestName = "Collection.json"

    private struct Manifest: Codable {
        let version: Int
        let project: MIDIProject
        let assets: [String: Data]
    }

    private enum Failure: LocalizedError {
        case invalid, damaged(String), missing(String), unavailable

        var errorDescription: String? {
            switch self {
            case .invalid: "Choose a collected project folder containing a valid Collection.json and regular media files."
            case .damaged(let name): "The collected file for “\(name)” is missing or changed. Restore the complete folder."
            case .missing(let name): "Could not collect “\(name)”. Relink its source and try again."
            case .unavailable: "Choose a different destination for the collected project."
            }
        }
    }

    private struct Link {
        let data: Data
        let scoped: Bool
        let name: String
        let bank: Bool
    }

    private static func relink(_ song: MIDIComposition, using transform: (Link) throws -> (Data, Bool)) throws -> MIDIComposition {
        var updated = song
        for (index, stem) in song.stems.enumerated() {
            let (data, scoped) = try transform(Link(data: stem.bookmark, scoped: stem.scoped, name: stem.name, bank: false))
            updated.stems[index] = AudioStem(id: stem.id, name: stem.name, bookmark: data, scoped: scoped,
                                              rate: stem.rate, frames: stem.frames, peaks: stem.peaks,
                                              regions: stem.regions, volume: stem.volume, pan: stem.pan,
                                              equalizer: stem.equalizer, muted: stem.muted, solo: stem.solo,
                                              trackColor: stem.trackColor, trackNotes: stem.trackNotes)
        }
        for (index, track) in song.tracks.enumerated() {
            guard let patch = track.customPatch else { continue }
            let source = patch.source
            let (data, scoped) = try transform(Link(data: source.bookmark, scoped: source.scoped, name: source.name, bank: true))
            let bank = SoundBankSource(id: source.id, name: source.name, bookmark: data, scoped: scoped)
            updated.tracks[index].customPatch = SoundBankPatch(source: bank, msb: patch.msb, name: patch.name)
        }
        return updated
    }

    static func export(_ song: MIDIComposition, title: String, into parent: URL) async throws -> URL {
        try await access(parent) {
            _ = try MIDIProject(song).data()
            let manager = FileManager.default
            let stage = parent.appendingPathComponent(".Resona-\(UUID().uuidString)", isDirectory: true)
            try manager.createDirectory(at: stage, withIntermediateDirectories: false)
            var published = false
            defer { if !published { try? manager.removeItem(at: stage) } }
            var names = [String: String]()
            var assets = [String: Data]()
            let portable = try relink(song) { link in
                try Task.checkCancellation()
                var stale = false
                var options: URL.BookmarkResolutionOptions = [.withoutMounting, .withoutUI]
                if link.scoped { options.insert(.withSecurityScope) }
                guard let source = try? URL(resolvingBookmarkData: link.data, options: options, relativeTo: nil,
                                            bookmarkDataIsStale: &stale), source.isFileURL else { throw Failure.missing(link.name) }
                let scoped = source.startAccessingSecurityScopedResource()
                defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                let file = source.resolvingSymlinksInPath()
                let key = file.path
                if let known = names[key] { return (Data(known.utf8), false) }
                let ext = file.pathExtension.lowercased()
                guard regular(file), !link.bank || SoundBankSource.extensions.contains(ext) else {
                    throw Failure.missing(link.name)
                }
                let name = UUID().uuidString + "." + (validExtension(ext) ? ext : "audio")
                let destination = stage.appendingPathComponent(name)
                assets[name] = try digest(file, copyingTo: destination)
                names[key] = name
                return (Data(name.utf8), false)
            }
            let manifest = Manifest(version: 1, project: MIDIProject(portable), assets: assets)
            let bytes = try JSONEncoder().encode(manifest)
            guard bytes.count <= manifestLimit else { throw Failure.invalid }
            try bytes.write(to: stage.appendingPathComponent(manifestName), options: .withoutOverwriting)
            try checkMedia(portable, in: stage, assets: assets, verifyDigest: false)
            let base = folderName(title)
            for index in 1...9999 {
                try Task.checkCancellation()
                let url = parent.appendingPathComponent(index == 1 ? base : "\(base) \(index)", isDirectory: true)
                guard (try? manager.attributesOfItem(atPath: url.path)) == nil else { continue }
                try manager.moveItem(at: stage, to: url)
                published = true
                return url
            }
            throw Failure.unavailable
        }
    }

    static func open(_ folder: URL) async throws -> MIDIComposition {
        try await access(folder) {
            let manifest = folder.appendingPathComponent(manifestName)
            guard regular(manifest), let length = try manifest.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  length <= manifestLimit else { throw Failure.invalid }
            let bytes = try Data(contentsOf: manifest)
            guard let decoded = try? JSONDecoder().decode(Manifest.self, from: bytes),
                  decoded.version == 1 else { throw Failure.invalid }
            _ = try decoded.project.data()
            return try checkMedia(decoded.project.composition, in: folder, assets: decoded.assets, verifyDigest: true)
        }
    }

    @discardableResult
    private static func checkMedia(_ song: MIDIComposition, in folder: URL, assets: [String: Data],
                                   verifyDigest: Bool) throws -> MIDIComposition {
        var links = [String: (Data, Bool)]()
        let result = try relink(song) { link in
            try Task.checkCancellation()
            guard !link.scoped, let name = String(data: link.data, encoding: .utf8) else { throw Failure.invalid }
            let pair = name.split(separator: ".", omittingEmptySubsequences: false)
            guard pair.count == 2, let uuid = UUID(uuidString: String(pair[0])), uuid.uuidString == pair[0],
                  validExtension(String(pair[1])), !link.bank || SoundBankSource.extensions.contains(String(pair[1])),
                  let expected = assets[name] else { throw Failure.invalid }
            if let known = links[name] { return known }
            let file = folder.appendingPathComponent(name)
            guard regular(file) else { throw Failure.damaged(link.name) }
            if verifyDigest, try digest(file) != expected { throw Failure.damaged(link.name) }
            let scoped = try? file.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
            let data = try scoped ?? file.bookmarkData(options: .minimalBookmark)
            links[name] = (data, scoped != nil)
            return (data, scoped != nil)
        }
        guard links.count == assets.count else { throw Failure.invalid }
        for stem in result.stems {
            try Task.checkCancellation()
            _ = try stem.open()
        }
        var banks = [Data: [MIDIInstrument]]()
        for track in result.tracks {
            guard let patch = track.customPatch else { continue }
            try Task.checkCancellation()
            let data = patch.source.bookmark
            if banks[data] == nil { banks[data] = try patch.source.patches() }
            guard banks[data]?.contains(where: {
                $0.customPatch?.msb == patch.msb && $0.bank == (track.variation ?? 0) && $0.program == track.program
            }) == true else { throw SoundBankSource.Failure.patch(patch.name, patch.source.name) }
        }
        return result
    }

    private static let manifestLimit = 128 * 1024 * 1024

    private static func validExtension(_ ext: String) -> Bool {
        (1...12).contains(ext.utf8.count) && ext.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
    }

    private static func regular(_ file: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        return attributes?[.type] as? FileAttributeType == .typeRegular
    }

    private static func folderName(_ title: String) -> String {
        let separators = CharacterSet.controlCharacters.union(.whitespacesAndNewlines)
            .union(CharacterSet(charactersIn: "/:\\"))
        let clean = title.components(separatedBy: separators).filter { !$0.isEmpty }.joined(separator: " ")
        var base = ""
        for char in clean.trimmingCharacters(in: CharacterSet(charactersIn: " .")) {
            guard base.utf8.count + char.utf8.count <= 160 else { break }
            base.append(char)
        }
        return (base.isEmpty ? "Project" : base) + " - Collected"
    }

    private static func digest(_ file: URL, copyingTo destination: URL? = nil) throws -> Data {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let output = try destination.map { url in
            try Data().write(to: url, options: .withoutOverwriting)
            return try FileHandle(forWritingTo: url)
        }
        defer { try? output?.close() }
        var hash = SHA256()
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
            try output?.write(contentsOf: chunk)
        }
        try output?.synchronize()
        return Data(hash.finalize())
    }

    private static func access<T: Sendable>(_ folder: URL, operation: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let job = Task.detached(priority: .userInitiated) {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            guard folder.isFileURL,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: folder.path),
                  attrs[.type] as? FileAttributeType == .typeDirectory else { throw Failure.invalid }
            try Task.checkCancellation()
            return try operation()
        }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }
}
