import SwiftUI

/// Virtual children of a score measure. Positions use the same coordinates
/// as the rendered noteheads, including displaced seconds within a chord.
struct ScoreAccessibility: View {
    let glyphs: [ScoreGlyph]
    let selection: Set<UUID>
    let select: (UUID) -> Void
    let transpose: (UUID, Int) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(glyphs.compactMap(Note.init)) { note in
                let id = note.id.source
                Color.clear
                    .frame(width: 18, height: 18)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(note.label)
                    .accessibilityValue(note.value)
                    .accessibilityHint("Activate to select. Adjust to transpose by one semitone.")
                    .accessibilityAddTraits(selection.contains(id) ? [.isButton, .isSelected] : .isButton)
                    .accessibilitySortPriority(-Double(note.id.tick))
                    .accessibilityAction { select(id) }
                    .accessibilityAdjustableAction { direction in
                        let step = direction == .increment ? 1 : -1
                        if (0...127).contains(note.pitch + step) { transpose(id, step) }
                    }
                    .position(note.glyph.center)
            }
        }
        .allowsHitTesting(false)
    }

    private struct Note: Identifiable {
        // Tied fragments and loop iterations have distinct positions but
        // actions always address the original editable note.
        struct ID: Hashable {
            let source: UUID
            let tick: Int
        }

        let id: ID
        let pitch: Int
        let glyph: ScoreGlyph

        init?(_ glyph: ScoreGlyph) {
            let event = glyph.event
            guard let source = event.id, let pitch = event.pitch, (0...127).contains(pitch) else { return nil }
            self.id = ID(source: source, tick: event.tick)
            self.pitch = pitch
            self.glyph = glyph
        }

        var label: String {
            let event = glyph.event
            let staff = event.bass ? "Bass" : "Treble"
            let kind = event.tiedFrom ? "tied continuation" : "note"
            return "\(staff) \(kind), tick \(event.tick)"
        }

        var value: String {
            let event = glyph.event
            let name: String
            // Repeated and tied pitches can omit the accidental. The staff
            // position still identifies the letter used to spell the note.
            if ScoreLayout.pitch(y: glyph.center.y - 100) == pitch + 1 {
                name = String(MIDINote.name(pitch + 1).prefix(1)) + " flat \(pitch / 12 - 1)"
            } else {
                name = MIDINote.name(pitch).replacingOccurrences(of: "♯", with: " sharp ")
            }
            let duration = event.duration == 1 ? "1 tick" : "\(event.duration) ticks"
            return "\(name), \(duration)" + (event.muted ? ", muted" : "")
        }
    }
}
