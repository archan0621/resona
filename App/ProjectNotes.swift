import SwiftUI

enum ProjectNotesTarget: Hashable {
    case project
    case midi(UUID)
    case audio(UUID)

    static func track(in song: MIDIComposition, audioSelection: UUID?) -> Self {
        if let audioSelection,
           let stem = song.stems.first(where: { $0.regions.contains { $0.id == audioSelection } }) {
            return .audio(stem.id)
        }
        return .midi(song.current.id)
    }

    func text(in song: MIDIComposition) -> String {
        switch self {
        case .project: song.projectNotes ?? ""
        case .midi(let id): song.tracks.first { $0.id == id }?.trackNotes ?? ""
        case .audio(let id): song.stems.first { $0.id == id }?.trackNotes ?? ""
        }
    }

    // A text view can finish editing after selection or track order changes.
    // Resolve its original owner by identity and ignore a removed track.
    func write(_ text: String, to song: inout MIDIComposition) {
        let value = text.isEmpty ? nil : text
        switch self {
        case .project:
            song.projectNotes = value
        case .midi(let id):
            guard let index = song.tracks.firstIndex(where: { $0.id == id }) else { return }
            song.tracks[index].trackNotes = value
        case .audio(let id):
            guard let index = song.stems.firstIndex(where: { $0.id == id }) else { return }
            song.stems[index].trackNotes = value
        }
    }
}

struct ProjectNotes: View {
    @Binding var song: MIDIComposition
    let audioSelection: UUID?
    let editing: (Bool) -> Void
    let close: () -> Void
    @State private var trackMode = false

    var body: some View {
        let target = trackMode ? ProjectNotesTarget.track(in: song, audioSelection: audioSelection) : .project
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Notes", systemImage: "note.text").font(.headline)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Notes")
                .help("Close Notes")
            }
            .padding(.horizontal, 12).frame(height: 36)
            Picker("Notes", selection: $trackMode) {
                Text("Project").tag(false)
                Text("Track").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 10).padding(.bottom, 10)
            if trackMode {
                trackHeading(target)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1).padding(.horizontal, 12).padding(.bottom, 10)
            }
            Divider()
            NotesEditor(song: $song, target: target, editing: editing)
                .id(target)
        }
        .background(Color(white: 0.145))
        .overlay(alignment: .leading) { Divider() }
    }

    @ViewBuilder
    private func trackHeading(_ target: ProjectNotesTarget) -> some View {
        if case .audio(let id) = target, let stem = song.stems.first(where: { $0.id == id }) {
            Label(stem.name, systemImage: "waveform")
                .foregroundStyle(stem.trackColor?.color ?? .cyan)
        } else {
            Label(song.current.title, systemImage: "pianokeys")
                .foregroundStyle(song.current.trackColor?.color ?? .mint)
        }
    }
}

private struct NotesEditor: View {
    @Binding var song: MIDIComposition
    let target: ProjectNotesTarget
    let editing: (Bool) -> Void
    @FocusState private var focused: Bool
    @State private var changed = false

    private var text: Binding<String> {
        Binding(get: { target.text(in: song) }, set: { value in
            guard target.text(in: song) != value else { return }
            if !changed {
                editing(true)
                changed = true
            }
            target.write(value, to: &song)
        })
    }

    var body: some View {
        let value = target.text(in: song)
        let project = target == .project
        VStack(spacing: 0) {
            TextEditor(text: text)
                .focused($focused)
                .font(.body)
                .lineSpacing(3)
                .scrollContentBackground(.hidden)
                .overlay(alignment: .topLeading) {
                    if value.isEmpty {
                        Text(project ? "Write project notes…" : "Write track notes…")
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
                .padding(8)
                .background(Color(white: 0.105))
                .accessibilityLabel(project ? "Project Notes" : "Track Notes")
                .onExitCommand { focused = false }
            Divider()
            HStack(spacing: 10) {
                Text("\(value.count) characters")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.plain)
                .disabled(value.isEmpty)
                .help("Copy Notes")
                .accessibilityLabel("Copy Notes")
                Button(focused ? "Done" : "Edit") { focused.toggle() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12).frame(height: 32)
        }
        .onChange(of: focused) { _, active in if !active { finish() } }
        .onDisappear { finish() }
    }

    private func finish() {
        guard changed else { return }
        changed = false
        editing(false)
    }
}
