import AppKit
import SwiftUI

/// Keep typing routed to the document even while mouse-playing the child panel.
private final class PianoWindow: NSPanel {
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
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2,
                                         y: frame.minY + max(12, (frame.height - panel.frame.height) * 0.35)))
            if let screen = parent.screen {
                panel.setFrame(panel.constrainFrameRect(panel.frame, to: screen), display: false)
            }
            parent.addChildWindow(panel, ordered: .above)
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(hideForSheet), name: NSWindow.willBeginSheetNotification, object: parent)
            center.addObserver(self, selector: #selector(showAfterSheet), name: NSWindow.didEndSheetNotification, object: parent)
            if parent.attachedSheet == nil { panel.orderFront(nil) }
        }

        @objc private func hideForSheet() { panel?.orderOut(nil) }
        @objc private func showAfterSheet() { panel?.orderFront(nil) }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            closeAction?()
            return false
        }

        private func hide() {
            NotificationCenter.default.removeObserver(self, name: NSWindow.willBeginSheetNotification, object: nil)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didEndSheetNotification, object: nil)
            guard let panel else { return }
            panel.parent?.removeChildWindow(panel)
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
