import AppKit
import SwiftUI

struct LargeTimeReading: Equatable {
    let beats: String
    let time: String
    let signature: String
    let bpm: Int
    let status: String

    @MainActor
    init(song: MIDIComposition, transport: MIDITransport) {
        self.init(song: song, tick: transport.tick(bpm: song.bpm),
                  playing: transport.isPlaying, countIn: transport.remainingBeats)
    }

    init(song: MIDIComposition, tick: Int, playing: Bool = false, countIn: Int = 0) {
        let cursor = min(max(tick, 0), song.endTick)
        let position = min(cursor, song.endTick - 1)
        let meter = song.meter.at(position)
        let bar = song.meter.bar(at: position)
        let local = position - song.meter.tick(atBar: bar)
        let unit = meter.beatTicks
        beats = String(format: "%04d  %02d  %03d", bar + 1, local / unit + 1, local % unit)
        time = Self.clock(song.tempoMap.seconds(at: Double(cursor)))
        signature = meter.title
        bpm = song.tempoMap.bpm(at: position)
        status = countIn > 0 ? "COUNT IN  \(countIn)" : playing ? "PLAY" : "STOP"
    }

    static func clock(_ seconds: Double) -> String {
        let ms = Int((seconds * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }
}

extension View {
    func largeTimeDisplays(song: MIDIComposition, transport: MIDITransport,
                           beats: Binding<Bool>, time: Binding<Bool>) -> some View {
        background {
            LargeTimePanels(song: song, transport: transport, beats: beats, time: time)
                .frame(width: 0, height: 0)
        }
    }
}

private struct LargeTimePanels: View {
    let song: MIDIComposition
    @ObservedObject var transport: MIDITransport
    @Binding var beats: Bool
    @Binding var time: Bool

    var body: some View {
        if beats || time {
            let reading = LargeTimeReading(song: song, transport: transport)
            ZStack {
                if beats { LargeTimePanel(clock: false, reading: reading, shown: $beats) }
                if time { LargeTimePanel(clock: true, reading: reading, shown: $time) }
            }
        }
    }
}

private struct LargeTimeFace: View {
    let clock: Bool
    let reading: LargeTimeReading

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width / 8.4, proxy.size.height / 1.78)
            let accent = clock ? Color.cyan : Color.mint
            VStack(spacing: size * 0.04) {
                Text(clock ? reading.time : reading.beats)
                    .font(.system(size: size, weight: .medium, design: .monospaced))
                    .foregroundStyle(accent)
                HStack {
                    Text(reading.status).foregroundStyle(accent)
                    Spacer()
                    Text(clock ? "H : M : S . MS" : "BAR · BEAT · TICK")
                    Spacer()
                    Text("\(reading.bpm) BPM   \(reading.signature)")
                }
                .font(.system(size: max(10, size * 0.17), weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.8))
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .padding(.horizontal, size * 0.25)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(red: 0.035, green: 0.058, blue: 0.074))
    }
}

private final class TimePanelWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct LargeTimePanel: NSViewRepresentable {
    let clock: Bool
    let reading: LargeTimeReading
    @Binding var shown: Bool

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ anchor: Anchor, context: Context) { anchor.update(self) }

    static func dismantleNSView(_ anchor: Anchor, coordinator: ()) { anchor.dispose() }

    final class Anchor: NSView, NSWindowDelegate {
        private static let beatFrames = NSMapTable<NSWindow, NSValue>.weakToStrongObjects()
        private static let timeFrames = NSMapTable<NSWindow, NSValue>.weakToStrongObjects()
        private var frames: NSMapTable<NSWindow, NSValue> { clock ? Self.timeFrames : Self.beatFrames }
        private var clock = false
        private var shown: Binding<Bool>?
        private var host: NSHostingView<LargeTimeFace>?
        private var panel: TimePanelWindow?

        func update(_ value: LargeTimePanel) {
            shown = value.$shown
            clock = value.clock
            let face = LargeTimeFace(clock: clock, reading: value.reading)
            if let host {
                if host.rootView.reading != value.reading { host.rootView = face }
                return
            }
            let host = NSHostingView(rootView: face)
            host.sizingOptions = []
            let panel = TimePanelWindow(contentRect: NSRect(x: 0, y: 0, width: 482, height: 116),
                                        styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
            panel.title = clock ? "Project Time" : "Beats"
            panel.isReleasedWhenClosed = false
            panel.isFloatingPanel = true
            panel.level = .normal
            panel.isMovableByWindowBackground = true
            panel.hidesOnDeactivate = true
            panel.collectionBehavior = [.fullScreenAuxiliary]
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.contentView = host
            panel.contentMinSize = NSSize(width: 290, height: 80)
            panel.delegate = self
            self.panel = panel
            self.host = host
            attach()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            attach()
        }

        override func viewDidHide() {
            super.viewDidHide()
            detach()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            attach()
        }

        private func attach() {
            guard let parent = window, let panel, panel.parent == nil, !isHiddenOrHasHiddenAncestor else { return }
            var frame = panel.frame
            frame.origin.x = parent.frame.maxX - frame.width - 28
            frame.origin.y = parent.frame.maxY - 108 - frame.height - (clock ? frame.height + 12 : 0)
            frame = frames.object(forKey: parent)?.rectValue ?? frame
            let screen = NSScreen.screens.first { $0.visibleFrame.contains(NSPoint(x: frame.midX, y: frame.midY)) }
            if let area = (screen ?? parent.screen ?? NSScreen.main)?.visibleFrame {
                frame.size.width = min(frame.width, area.width)
                frame.size.height = min(frame.height, area.height)
                frame.origin.x = min(max(area.minX, frame.minX), area.maxX - frame.width)
                frame.origin.y = min(max(area.minY, frame.minY), area.maxY - frame.height)
            }
            panel.setFrame(frame, display: false)
            parent.addChildWindow(panel, ordered: .above)
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(hide), name: NSWindow.willBeginSheetNotification, object: parent)
            center.addObserver(self, selector: #selector(restore), name: NSWindow.didEndSheetNotification, object: parent)
            if parent.attachedSheet == nil { panel.orderFront(nil) } else { hide() }
        }

        @objc private func hide() { panel?.orderOut(nil) }

        @objc private func restore() {
            DispatchQueue.main.async { [weak self] in
                guard let panel = self?.panel, let parent = panel.parent, parent.attachedSheet == nil else { return }
                panel.orderFront(nil)
            }
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            shown?.wrappedValue = false
            return false
        }

        private func detach() {
            guard let panel, let parent = panel.parent else { return }
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.willBeginSheetNotification, object: parent)
            center.removeObserver(self, name: NSWindow.didEndSheetNotification, object: parent)
            frames.setObject(NSValue(rect: panel.frame), forKey: parent)
            parent.removeChildWindow(panel)
            hide()
        }

        func dispose() {
            detach()
            panel?.delegate = nil
            panel?.contentView = nil
            panel?.close()
            panel = nil
            host = nil
            shown = nil
        }
    }
}
