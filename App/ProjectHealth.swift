import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum ProjectHealth {
    enum Target: Hashable, Sendable {
        case audio(UUID), bank(UUID), instrumentFX(UUID), audioFX(UUID), outputFX

        var isEffect: Bool {
            switch self {
            case .audio, .bank: false
            default: true
            }
        }

        func bypass(in song: inout MIDIComposition) {
            switch self {
            case .instrumentFX(let id):
                if let index = song.tracks.firstIndex(where: { $0.id == id }) {
                    song.tracks[index].equalizer?.audioUnit?.bypassed = true
                }
            case .audioFX(let id):
                if let index = song.stems.firstIndex(where: { $0.id == id }) {
                    song.stems[index].equalizer?.audioUnit?.bypassed = true
                }
            case .outputFX: song.outputEQ?.audioUnit?.bypassed = true
            default: break
            }
        }

        func relink(_ url: URL, in song: inout MIDIComposition) throws {
            switch self {
            case .audio(let id):
                try song.addStems([AudioStem.read(url, at: 0)], replacing: id)
            case .bank(let id):
                guard let index = song.tracks.firstIndex(where: { $0.id == id }),
                      let patch = song.tracks[index].customPatch else { throw MIDIProject.Failure.invalid }
                let (source, voices) = try SoundBankSource.open(url)
                guard let replacement = ProjectHealth.match(song.tracks[index], voices: voices) else {
                    throw SoundBankSource.Failure.patch(patch.name, source.name)
                }
                song.tracks[index].customPatch = replacement
            default: throw MIDIProject.Failure.invalid
            }
        }
    }

    struct Check: Identifiable, Sendable {
        let id: Target
        let channel: String
        let resource: String
        let issue: String?
    }

    static func match(_ track: MIDITrack, voices: [MIDIInstrument]) -> SoundBankPatch? {
        guard let patch = track.customPatch else { return nil }
        return voices.first {
            $0.customPatch?.msb == patch.msb && $0.bank == (track.variation ?? 0)
                && $0.program == track.program && $0.drums == track.drums
        }?.customPatch
    }

    static func scan(_ song: MIDIComposition,
                     discover: () -> [HostedEffect.Component] = HostedEffect.Component.discover) -> [Check] {
        var checks = [Check]()
        var banks = [SoundBankSource: [MIDIInstrument]]()
        var components: [HostedEffect.Component]?
        func checkEffect(_ effect: HostedEffect?, _ target: Target, _ channel: String) {
            guard let effect, !effect.bypassed else { return }
            if components == nil { components = discover() }
            let available = components?.contains {
                $0.subtype == effect.component.subtype && $0.manufacturer == effect.component.manufacturer
            } == true
            checks.append(Check(id: target, channel: channel, resource: effect.component.name,
                                issue: available ? nil : "Audio Unit unavailable"))
        }

        for (index, track) in song.tracks.enumerated() {
            if Task.isCancelled { return [] }
            let channel = "MIDI \(index + 1) · \(track.title)"
            if let patch = track.customPatch {
                if banks[patch.source] == nil {
                    banks[patch.source] = (try? patch.source.patches()) ?? []
                }
                let voices = banks[patch.source] ?? []
                let found = match(track, voices: voices) != nil
                let issue = voices.isEmpty ? "Sound bank unreadable" : "Patch unavailable"
                checks.append(Check(id: .bank(track.id), channel: channel,
                                    resource: "\(patch.source.name) · \(patch.name)", issue: found ? nil : issue))
            }
            checkEffect(track.equalizer?.audioUnit, .instrumentFX(track.id), channel)
        }
        for (index, stem) in song.stems.enumerated() {
            if Task.isCancelled { return [] }
            let channel = "Audio \(index + 1) · \(stem.name)"
            let readable = (try? stem.open()) != nil
            checks.append(Check(id: .audio(stem.id), channel: channel, resource: stem.name,
                                issue: readable ? nil : "Audio file missing or changed"))
            checkEffect(stem.equalizer?.audioUnit, .audioFX(stem.id), channel)
        }
        checkEffect(song.outputEQ?.audioUnit, .outputFX, "Stereo Out")
        return checks.filter { $0.issue != nil } + checks.filter { $0.issue == nil }
    }
}

struct ProjectHealthSheet: View {
    let song: MIDIComposition
    let apply: (MIDIComposition) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: MIDIComposition
    @State private var checks = [ProjectHealth.Check]()
    @State private var busy = true
    @State private var failure: String?
    @State private var job = UUID()
    @State private var replacement: (ProjectHealth.Target, URL)?

    init(song: MIDIComposition, apply: @escaping (MIDIComposition) -> Void) {
        self.song = song
        self.apply = apply
        _draft = State(initialValue: song)
    }

    var body: some View {
        let issues = checks.filter { $0.issue != nil }.count
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Project Health", systemImage: "stethoscope").font(.title2.bold())
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Check Again") { job = UUID() }.disabled(busy)
            }
            Text(busy ? "Checking project resources…" :
                    "Issues  \(issues)   ·   References checked  \(checks.count)")
                .foregroundStyle(.secondary)
            List(checks) { check in
                HStack(spacing: 12) {
                    Image(systemName: check.issue == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(check.issue == nil ? Color.mint : Color.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(check.channel).fontWeight(.medium).lineLimit(1)
                        Text(check.resource).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if let issue = check.issue { Text(issue).foregroundStyle(.orange).font(.caption) }
                    }.help(check.channel + "\n" + check.resource)
                    Spacer()
                    if check.issue != nil {
                        if check.id.isEffect {
                            Button("Bypass") {
                                check.id.bypass(in: &draft)
                                checks.removeAll { $0.id == check.id }
                            }
                        } else {
                            Button("Relink…") { choose(check.id) }
                        }
                    }
                }.padding(.vertical, 5)
            }
            .listStyle(.inset).disabled(busy)
            .overlay {
                if checks.isEmpty && !busy {
                    Text("No audio files, custom sound banks or active Audio Units.").foregroundStyle(.secondary)
                }
            }
            if let failure { Text(failure).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Text(draft == song ? "Bypassed effects are skipped." : "Repairs are pending until you apply.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Repairs") {
                    apply(draft)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(busy || draft == song)
            }
        }
        .padding(20).frame(width: 580, height: 460)
        .environment(\.colorScheme, .dark).tint(.mint)
        .task(id: job) {
            busy = true
            failure = nil
            let work = Task.detached(priority: .userInitiated) { [draft, replacement] in
                var result = draft
                if let (target, url) = replacement { try target.relink(url, in: &result) }
                return (result, ProjectHealth.scan(result))
            }
            do {
                let (result, report) = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                guard !Task.isCancelled else { return }
                draft = result
                checks = report
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
            replacement = nil
            busy = false
        }
    }

    private func choose(_ target: ProjectHealth.Target) {
        let panel = NSOpenPanel()
        if case .bank = target {
            panel.title = "Relink Sound Bank"
            panel.message = "Choose a bank with the same bank and program numbers for this track."
            panel.allowedContentTypes = SoundBankSource.extensions.map {
                UTType(filenameExtension: $0) ?? UTType(importedAs: "com.resona." + $0)
            }
        } else {
            panel.title = "Relink Audio File"
            panel.allowedContentTypes = [.audio]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        replacement = (target, url)
        job = UUID()
    }
}
