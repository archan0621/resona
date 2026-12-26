import AppKit
import SwiftUI

@main
struct ResonaApp: App {
    @NSApplicationDelegateAdaptor(ResonaAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Resona") {
            ResonaWorkspace()
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        .commands {
            ProjectCommands()
            WorkspaceCommands()
        }
    }
}

private struct ResonaWorkspace: View {
    @StateObject private var handoff = MasterHandoff()
    @State private var toolbarSwitching = false

    var body: some View {
        // Keep the native tab lifecycle for editor state, input routing and audio teardown.
        TabView(selection: $handoff.tab) {
            page(.midi) { MIDIEditorView(handoff: handoff) }
            page(.autoMaster) { AutoMasterView(handoff: handoff) }
            page(.compare) { ContentView() }
            page(.master) { MasteringView() }
        }
        .frame(minWidth: 740, minHeight: 460)
        .focusedSceneValue(\.workspaceTab, $handoff.tab)
        .toolbar {
            if toolbarSwitching {
                ToolbarItem(placement: .primaryAction) {
                    WorkspacePicker(selection: $handoff.tab).fixedSize()
                }
            }
        }
    }

    private func page<Content: View>(_ tab: MasterHandoff.Tab, @ViewBuilder content: () -> Content) -> some View {
        content()
            .background(WorkspaceTabHost(enabled: $toolbarSwitching))
            .tabItem { Label(tab.title, systemImage: tab.icon) }
            .tag(tab)
    }
}

// Only replace the strip when the system provides a native tab view with visible tabs.
// Other host implementations retain their built-in picker and the same menu commands.
private struct WorkspaceTabHost: NSViewRepresentable {
    @Binding var enabled: Bool

    final class Attachment: NSView {
        var didHideTabs: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { @MainActor [weak self] in
                guard let self, window != nil else { return }
                var parent = superview
                while let view = parent {
                    if let tabs = view as? NSTabView {
                        guard tabs.tabPosition != .none else { return }
                        tabs.tabPosition = .none
                        tabs.tabViewBorderType = .none
                        didHideTabs?()
                        return
                    }
                    parent = view.superview
                }
            }
        }
    }

    func makeNSView(context: Context) -> Attachment { Attachment() }

    func updateNSView(_ view: Attachment, context: Context) {
        view.didHideTabs = { enabled = true }
    }
}

private extension MasterHandoff.Tab {
    static let ordered: [Self] = [.midi, .autoMaster, .compare, .master]

    var title: String {
        switch self {
        case .midi: "MIDI"
        case .autoMaster: "Auto Master"
        case .compare: "Compare"
        case .master: "Master"
        }
    }

    var icon: String {
        switch self {
        case .midi: "pianokeys"
        case .autoMaster: "waveform.path"
        case .compare: "arrow.left.arrow.right"
        case .master: "slider.horizontal.3"
        }
    }
}

private struct WorkspacePicker: NSViewRepresentable {
    @Binding var selection: MasterHandoff.Tab

    final class Coordinator: NSObject {
        var selection: Binding<MasterHandoff.Tab>
        init(_ selection: Binding<MasterHandoff.Tab>) { self.selection = selection }

        @MainActor @objc func choose(_ sender: NSSegmentedControl) {
            let tabs = MasterHandoff.Tab.ordered
            guard tabs.indices.contains(sender.selectedSegment) else { return }
            selection.wrappedValue = tabs[sender.selectedSegment]
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selection) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let tabs = MasterHandoff.Tab.ordered
        let control = NSSegmentedControl(labels: tabs.map(\.title), trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.choose(_:)))
        control.controlSize = .small
        control.refusesFirstResponder = true
        control.setAccessibilityLabel("Workspace")
        for (index, tab) in tabs.enumerated() {
            control.setImage(NSImage(systemSymbolName: tab.icon, accessibilityDescription: tab.title),
                             forSegment: index)
            control.setToolTip("\(tab.title) (⌘\(index + 1))", forSegment: index)
        }
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        control.selectedSegment = MasterHandoff.Tab.ordered.firstIndex(of: selection) ?? 0
    }
}

private struct WorkspaceTabKey: FocusedValueKey {
    typealias Value = Binding<MasterHandoff.Tab>
}

private extension FocusedValues {
    var workspaceTab: Binding<MasterHandoff.Tab>? {
        get { self[WorkspaceTabKey.self] }
        set { self[WorkspaceTabKey.self] = newValue }
    }
}

private struct WorkspaceCommands: Commands {
    @FocusedBinding(\.workspaceTab) private var selection

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Divider()
            ForEach(Array(MasterHandoff.Tab.ordered.enumerated()), id: \.offset) { index, tab in
                Button { selection = tab } label: { Label(tab.title, systemImage: tab.icon) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .disabled(selection == nil)
            }
        }
    }
}

@MainActor
final class ResonaAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        MasteringDirectory.cleanUpOnTermination()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        NativeAudioJobs.shared.requestTermination(sender)
    }
}

@MainActor
final class NativeAudioJobs {
    static let shared = NativeAudioJobs()

    private var count = 0
    private var isTerminating = false
    private var pendingReply: NSApplication?

    func run<T>(_ operation: @MainActor () async throws -> T) async throws -> T {
        guard !isTerminating else { throw CancellationError() }
        count += 1
        defer {
            count -= 1
            if count == 0, let application = pendingReply {
                pendingReply = nil
                Task { @MainActor in application.reply(toApplicationShouldTerminate: true) }
            }
        }
        return try await operation()
    }

    func requestTermination(_ application: NSApplication) -> NSApplication.TerminateReply {
        isTerminating = true
        guard count > 0 || pendingReply != nil else { return .terminateNow }
        pendingReply = application
        return .terminateLater
    }
}
