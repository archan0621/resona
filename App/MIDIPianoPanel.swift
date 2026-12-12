import AppKit
import SwiftUI

/// Keep typing routed to the document even while mouse-playing the child panel.
private final class PianoWindow: NSPanel {
    // The SwiftUI anchor is recreated whenever the keyboard closes or docks.
    // Weak document keys keep placement local to the lifetime of each window.
    static let placements = NSMapTable<NSWindow, NSValue>.weakToStrongObjects()

    func place(_ proposed: NSRect, fallback: NSScreen?) {
        func area(_ screen: NSScreen) -> CGFloat {
            let overlap = screen.visibleFrame.intersection(proposed)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        let best = NSScreen.screens.filter { area($0) > 0 }.max { area($0) < area($1) }
        guard let bounds = (best ?? fallback ?? NSScreen.main)?.visibleFrame else { return }
        var target = proposed
        target.size.width = min(target.width, bounds.width)
        target.size.height = min(target.height, bounds.height)
        target.origin.x = max(bounds.minX, min(target.minX, bounds.maxX - target.width))
        target.origin.y = max(bounds.minY, min(target.minY, bounds.maxY - target.height))
        if frame != target { setFrame(target, display: isVisible) }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct MIDIPianoPanel<Content: View>: NSViewRepresentable {
    let title: String
    let dismiss: () -> Void
    let content: Content

    func makeNSView(context: Context) -> Anchor {
        Anchor()
    }

    func updateNSView(_ anchor: Anchor, context: Context) {
        anchor.update(self)
    }

    static func dismantleNSView(_ anchor: Anchor, coordinator: ()) {
        anchor.detach()
    }

    final class Anchor: NSView, NSWindowDelegate {
        private var closeAction: (() -> Void)?
        private var host: NSHostingView<Content>?
        private var panel: PianoWindow?

        func update(_ value: MIDIPianoPanel) {
            closeAction = value.dismiss
            if let host {
                host.rootView = value.content
            } else {
                let host = NSHostingView(rootView: value.content)
                host.sizingOptions = []
                self.host = host
                let panel = PianoWindow(contentRect: NSRect(x: 0, y: 0, width: 808, height: 320),
                                        styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .utilityWindow],
                                        backing: .buffered, defer: false)
                panel.isReleasedWhenClosed = false
                panel.isFloatingPanel = true
                panel.level = .normal
                panel.hidesOnDeactivate = true
                panel.collectionBehavior = [.fullScreenAuxiliary]
                panel.appearance = NSAppearance(named: .darkAqua)
                panel.contentView = host
                panel.contentMinSize = NSSize(width: 736, height: 288)
                panel.delegate = self
                self.panel = panel
            }
            panel?.title = value.title
            attach()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { hide() } else { attach() }
        }

        override func viewDidHide() {
            super.viewDidHide()
            hide()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            attach()
        }

        private func attach() {
            guard let parent = window, let panel, !isHiddenOrHasHiddenAncestor, panel.parent !== parent else { return }
            hide()
            let frame = parent.frame
            var initial = panel.frame
            initial.origin = NSPoint(x: frame.midX - initial.width / 2,
                                     y: frame.minY + max(12, (frame.height - initial.height) * 0.35))
            panel.place(PianoWindow.placements.object(forKey: parent)?.rectValue ?? initial, fallback: parent.screen)
            parent.addChildWindow(panel, ordered: .above)
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(hideForSheet), name: NSWindow.willBeginSheetNotification, object: parent)
            center.addObserver(self, selector: #selector(showAfterSheet), name: NSWindow.didEndSheetNotification, object: parent)
            center.addObserver(self, selector: #selector(fitDisplay), name: NSApplication.didChangeScreenParametersNotification, object: nil)
            if parent.attachedSheet == nil { panel.orderFront(nil) } else { panel.orderOut(nil) }
        }

        @objc private func hideForSheet() { panel?.orderOut(nil) }
        @objc private func showAfterSheet() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let parent = self.window, let panel = self.panel,
                      panel.parent === parent, parent.attachedSheet == nil, !self.isHiddenOrHasHiddenAncestor else { return }
                panel.orderFront(nil)
            }
        }

        @objc private func fitDisplay() {
            guard let panel, let parent = panel.parent else { return }
            panel.place(panel.frame, fallback: parent.screen)
        }

        func windowDidMove(_ notification: Notification) {
            // Wait for window tracking to finish before fitting a cross-display drag.
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(fitDisplay), object: nil)
            perform(#selector(fitDisplay), with: nil, afterDelay: 0.15)
        }

        func windowDidEndLiveResize(_ notification: Notification) { fitDisplay() }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            closeAction?()
            return false
        }

        private func hide() {
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(fitDisplay), object: nil)
            NotificationCenter.default.removeObserver(self, name: NSWindow.willBeginSheetNotification, object: nil)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didEndSheetNotification, object: nil)
            NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
            guard let panel else { return }
            if let parent = panel.parent {
                PianoWindow.placements.setObject(NSValue(rect: panel.frame), forKey: parent)
                parent.removeChildWindow(panel)
            }
            panel.orderOut(nil)
        }

        func detach() {
            hide()
            panel?.delegate = nil
            panel?.contentView = nil
            panel?.close()
            panel = nil
            host = nil
            closeAction = nil
        }
    }
}
