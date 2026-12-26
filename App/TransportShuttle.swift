import SwiftUI

extension MIDIComposition {
    /// A change inside a bar or beat shortens that unit. Looking up the tick
    /// just before the cursor also handles a reverse step exactly on a boundary.
    func shuttleTick(from tick: Int, forward: Bool, byBeat: Bool = false) -> Int {
        let cursor = min(endTick, max(0, tick))
        let lookup = forward ? cursor : max(0, cursor - 1)
        let next = forward ? 1 : 0
        let boundary = byBeat
            ? meter.tick(atBeat: meter.beat(at: lookup) + next)
            : meter.tick(atBar: meter.bar(at: lookup) + next)
        return max(0, min(endTick - 1, boundary))
    }
}

struct TransportShuttle: View {
    let song: MIDIComposition
    let transport: MIDITransport
    let seek: (Int) -> Void

    var body: some View {
        HStack(spacing: 1) {
            direction(forward: false)
            direction(forward: true)
        }
    }

    private func direction(forward: Bool) -> some View {
        ShuttleButton(forward: forward) { previous, byBeat in
            // During playback the clock advances between repeats. A held rewind
            // must continue from its last target instead of revisiting that bar.
            let cursor = previous ?? transport.tick(bpm: song.bpm)
            let target = song.shuttleTick(from: cursor, forward: forward, byBeat: byBeat)
            guard target != cursor else { return nil }
            seek(target)
            return target
        }
    }
}

private struct ShuttleButton: View {
    let forward: Bool
    let step: (Int?, Bool) -> Int?
    @Environment(\.isEnabled) private var enabled
    @State private var pressed = false
    @State private var repeated = false

    private var title: String { forward ? "Fast Forward" : "Rewind" }

    var body: some View {
        Button {
            // The native click is delivered on release, including keyboard and
            // accessibility activation. A hold has already moved the cursor.
            if !repeated { _ = step(nil, NSEvent.modifierFlags.contains(.option)) }
            repeated = false
        } label: {
            Image(systemName: forward ? "forward.fill" : "backward.fill")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 30, height: 29)
                .background(Color.black.opacity(0.30))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(pressed: $pressed))
        .accessibilityLabel(title)
        .accessibilityHint("Move one bar. Option moves one beat. Hold to accelerate.")
        .help(title + " one bar · Option-click for one beat · Hold to accelerate")
        .task(id: pressed && enabled) {
            guard pressed && enabled else { return }
            repeated = false
            let byBeat = NSEvent.modifierFlags.contains(.option)
            do {
                try await Task.sleep(for: .milliseconds(350))
                var cursor: Int?
                var delay = 210
                while !Task.isCancelled && pressed {
                    repeated = true
                    guard let next = step(cursor, byBeat) else { break }
                    cursor = next
                    try await Task.sleep(for: .milliseconds(delay))
                    delay = max(60, delay - 25)
                }
            } catch { return }
        }
    }

    private struct PressStyle: ButtonStyle {
        @Binding var pressed: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .background(.white.opacity(configuration.isPressed ? 0.25 : 0))
                .onChange(of: configuration.isPressed) { _, down in pressed = down }
        }
    }
}
