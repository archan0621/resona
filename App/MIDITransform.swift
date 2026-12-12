import SwiftUI

struct MIDITransformLoop {
    let original: MIDIComposition
    let preview: MIDIComposition
    let cycle: Range<Int>

    init?(original: MIDIComposition, preview: MIDIComposition, ids: Set<UUID>,
          previewIDs: Set<UUID>? = nil, inMix: Bool = false) {
        guard let before = RollNotes(original, ids: ids), let after = RollNotes(preview, ids: previewIDs ?? ids) else { return nil }
        // Keep the clock and beat phase fixed even when the first attack moves.
        let beat = MIDIComposition.ticksPerBeat
        let start = min(before.ticks.lowerBound, after.ticks.lowerBound) / beat * beat
        let end = (max(before.ticks.upperBound, after.ticks.upperBound) + beat - 1) / beat * beat
        cycle = start..<end
        self.original = inMix ? original : Self.isolate(original, selection: before)
        self.preview = inMix ? preview : Self.isolate(preview, selection: after)
    }

    private static func isolate(_ source: MIDIComposition, selection: RollNotes) -> MIDIComposition {
        var song = source
        song.stems = []
        song.tracks = song.tracks.compactMap { track in
            guard let events = selection.lanes[track.id] else { return nil }
            var part = track
            part.accompaniment = nil
            part.regionLayout = nil
            part.notes = events.filter { !track.isSilenced($0) }
            part.controls = track.playbackControls
            part.muted = false
            part.solo = false
            return part
        }
        song.active = 0
        return song
    }
}

struct MIDITransformAudition: View {
    let original: MIDIComposition
    let preview: MIDIComposition
    let ids: Set<UUID>
    @ObservedObject var transport: MIDITransport
    var previewIDs: Set<UUID>? = nil
    @State private var inMix = false
    @State private var active: MIDIComposition?
    @State private var modified = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                auditionButton("Original", usePreview: false)
                auditionButton("Preview", usePreview: true)
                Spacer()
                Toggle("In Mix", isOn: $inMix)
                    .toggleStyle(.button)
                    .help("Loop in the full arrangement with its current mute and solo settings")
            }
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(.red)
            }
        }
        .onChange(of: preview) { _, _ in stop() }
        .onChange(of: inMix) { _, _ in stop() }
        .task(id: transport.isPlaying) {
            // Only stem looping needs polling. Publishing the transport position
            // here would recompute the entire transformation on every frame.
            guard inMix, !original.stems.isEmpty else { return }
            while transport.isPlaying && !Task.isCancelled {
                transport.refillStems()
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        .onDisappear { stop() }
    }

    private func auditionButton(_ title: String, usePreview: Bool) -> some View {
        let playing = transport.isPlaying && modified == usePreview
        return Button {
            if playing { stop() } else { play(usePreview) }
        } label: {
            Label(title, systemImage: playing ? "stop.fill" : "play.fill")
                .frame(width: 90)
        }
        .tint(playing ? Color.green : nil)
        .accessibilityValue(playing ? "Playing" : "Stopped")
        .disabled(ids.isEmpty)
    }

    private func stop() {
        transport.stop()
        active = nil
        errorMessage = nil
    }

    private func play(_ usePreview: Bool) {
        guard let loop = MIDITransformLoop(original: original, preview: preview, ids: ids,
                                           previewIDs: previewIDs, inMix: inMix) else { return }
        errorMessage = nil
        let song = usePreview ? loop.preview : loop.original
        do {
            if let active, transport.isPlaying {
                try transport.synchronize(from: active, to: song)
            } else {
                try transport.play(song, cycle: loop.cycle)
            }
            active = song
            modified = usePreview
        } catch {
            stop()
            errorMessage = error.localizedDescription
        }
    }
}

/// Resolve a sheet's selection on a working copy so cancelling never unrolls a region.
struct MIDITransformSelection {
    let song: MIDIComposition
    let ids: Set<UUID>

    init?(_ original: MIDIComposition, selection: QuantizeSelection) {
        var working = original
        var targets = Set<UUID>()
        if !selection.notes.isEmpty {
            for track in original.tracks {
                targets.formUnion(track.notes.lazy.map(\.id).filter(selection.notes.contains))
            }
        } else if let range = selection.time {
            for region in original.current.loopedRegions
                where range.overlaps(region.ticks) && region.ticks.clamped(to: range) != region.ticks {
                working.current.makeLoopEditable(region.id)
            }
            targets = Set(working.notes.lazy.filter { range.contains($0.startTick) }.map(\.id))
        } else if !selection.regions.isEmpty {
            for part in original.tracks where selection.regions.contains(where: { $0.track == part.id }) {
                targets.formUnion(part.noteScope(time: nil, regions: selection.regions).map(\.id))
            }
        }
        guard !targets.isEmpty else { return nil }
        song = working
        ids = targets
    }
}
