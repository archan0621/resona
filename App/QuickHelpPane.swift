import SwiftUI

struct QuickHelpTopic {
    enum Kind: Hashable {
        case recording, audio, range, regions, notes, playback, track
    }

    struct Hint: Equatable {
        let action: String
        let detail: String

        init(_ action: String, _ detail: String) {
            self.action = action
            self.detail = detail
        }
    }

    let kind: Kind
    let title: String
    let subtitle: String
    let hints: [Hint]

    init(song: MIDIComposition, notes: Set<UUID> = [], regions: Int = 0, range: Range<Int>? = nil,
         audio: Bool = false, recording: Bool = false, playing: Bool = false) {
        let track = song.current
        let stop = Hint("Space", "Stop playback at the current position.")
        var tips: [Hint] = []
        if recording {
            kind = .recording
            title = "Recording MIDI"
            subtitle = track.title
            tips = [
                Hint("Play", "Use the piano or your MIDI controller. New notes are added to this track."),
                Hint("Finish", "Click Record again or press Space to keep this take."),
                Hint("Edit the take", "After recording, the new notes are selected in the piano roll.")
            ]
        } else if audio {
            kind = .audio
            title = "Audio Region"
            subtitle = "Waveform editing"
            tips = [
                Hint("Trim", "Drag a lower corner to trim the source. Drag the waveform to move it."),
                Hint("⌘T", "Place the playhead inside the region to split it there."),
                Hint("Fades", "Right-click the waveform and choose Region Gain & Fades.")
            ]
        } else if let range, !range.isEmpty {
            kind = .range
            title = "Time Selection"
            subtitle = "\(song.meter.position(range.lowerBound)) → \(song.meter.position(range.upperBound))"
            tips = [
                Hint("Ruler", "Drag across the ruler to change the selected time."),
                Hint("⌘L", "Toggle cycling to hear this range repeatedly."),
                Hint("Export", "Right-click the ruler and choose Export Selected Range as MIDI.")
            ]
        } else if regions > 0 {
            kind = .regions
            title = regions == 1 ? "MIDI Region" : "\(regions) MIDI Regions"
            subtitle = regions == 1 ? track.title : "Arrangement selection"
            tips = [
                Hint("⌥ Drag", "Copy the selection to another position. Shift-click to add or remove regions."),
                regions == 1
                    ? Hint("Resize", "Drag the start or end handle to change the region boundaries.")
                    : Hint("⌘J", "Join consecutive regions on each track. Their mute settings must match."),
                Hint("Export", regions == 1
                     ? "Right-click the region and choose Export Region as MIDI."
                     : "Right-click a selected region and choose Export Selected Regions as MIDI.")
            ]
        } else if !notes.isEmpty {
            kind = .notes
            title = notes.count == 1 ? "MIDI Note" : "\(notes.count) MIDI Notes"
            subtitle = "Piano roll selection"
            tips = [
                Hint("Draw tool", "Drag a note to move it or drag its edge to change its length. Option-drag to copy."),
                Hint("Velocity", "Control-Command-drag a note to change how hard it plays."),
                Hint("Export", "Right-click the piano roll and choose Export Selected Notes as MIDI.")
            ]
        } else if playing {
            kind = .playback
            title = "Playback"
            subtitle = track.title
            tips = [
                Hint("Seek", "Click the ruler to continue playing from another position."),
                Hint("⌘L", "Drag across the ruler, then toggle Cycle to repeat the passage."),
                Hint("Mixer", "Open the mixer to adjust track levels and pan while listening.")
            ]
        } else {
            kind = .track
            title = track.title
            subtitle = track.drums ? "Drum track" : "Instrument track"
            if track.muted {
                tips.append(Hint("Muted", "Click M on the track to hear it again."))
            } else if !track.solo && song.soloing {
                tips.append(Hint("Solo active", "Click S on this track to hear it alongside the soloed tracks."))
            }
            tips.append(Hint("⌘K", "Open the piano to play the selected instrument."))
            if track.notes.isEmpty {
                tips.append(Hint("Draw tool", "Click an empty piano roll cell to add a note. Drag to set its length."))
            } else if track.drums {
                tips.append(Hint("Separate drums", "Right-click a MIDI region and choose Separate MIDI Events → By Note Pitch."))
            } else {
                tips.append(Hint("Select", "Drag across regions to select them. Use the Select tool in the piano roll for individual notes."))
            }
            tips.append(Hint("Record", "Click Record to add a performance on this track."))
        }
        if playing && !recording { tips.insert(stop, at: 0) }
        hints = tips
    }
}

struct QuickHelpPane: View {
    let song: MIDIComposition
    let notes: Set<UUID>
    let regions: Int
    let range: Range<Int>?
    let audio: Bool
    let recording: Bool
    let playing: Bool
    let close: () -> Void

    var body: some View {
        let topic = QuickHelpTopic(song: song, notes: notes, regions: regions, range: range,
                                   audio: audio, recording: recording, playing: playing)
        VStack(spacing: 0) {
            HStack {
                Label("Quick Help", systemImage: "questionmark.circle").fontWeight(.semibold)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Close Quick Help").help("Close Quick Help")
            }
            .padding(.horizontal, 10).frame(height: 32)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(topic.title).font(.headline).lineLimit(2).help(topic.title)
                        Text(topic.subtitle).foregroundStyle(.secondary).lineLimit(2)
                    }
                    ForEach(topic.hints, id: \.action) { hint in
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            Text(hint.action).fontWeight(.semibold).foregroundStyle(.cyan)
                            Text(hint.detail).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .id(topic.kind)
        }
        .font(.system(size: 12))
        .frame(width: 220)
        .frame(maxHeight: .infinity)
        .background(Color(red: 0.12, green: 0.15, blue: 0.21))
    }
}
