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
    @State private var projectActions: ProjectActions?

    var body: some View {
        WorkspacePages(tab: handoff.tab, handoff: handoff, projectActions: $projectActions)
            .frame(minWidth: 740, maxWidth: .infinity, minHeight: 460, maxHeight: .infinity)
            .focusedSceneValue(\.workspaceTab, $handoff.tab)
            .focusedSceneValue(\.projectActions, handoff.tab == .midi ? projectActions : nil)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Workspace", selection: $handoff.tab) {
                            ForEach(MasterHandoff.Tab.ordered, id: \.self) { tab in
                                Label(tab.title, systemImage: tab.icon).tag(tab)
                            }
                        }.pickerStyle(.inline)
                    } label: {
                        Label(handoff.tab.title, systemImage: handoff.tab.icon)
                            .labelStyle(.titleAndIcon)
                    }
                    .help("Switch workspace (⌘1–⌘4)")
                }
            }
    }
}

// Each page retains its SwiftUI state while only the selected page is attached
// to the window. Detaching a page runs its normal input and audio cleanup.
private struct WorkspacePages: NSViewControllerRepresentable {
    let tab: MasterHandoff.Tab
    let handoff: MasterHandoff
    @Binding var projectActions: ProjectActions?

    final class Container: NSViewController {
        var pages = [MasterHandoff.Tab: NSViewController]()
        var active: MasterHandoff.Tab?

        override func loadView() {
            view = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 820))
        }

        func select(_ tab: MasterHandoff.Tab, make: () -> NSViewController) {
            guard active != tab else { return }
            if let active, let previous = pages[active] {
                if let responder = view.window?.firstResponder as? NSView, responder.isDescendant(of: previous.view) {
                    view.window?.makeFirstResponder(nil)
                }
                previous.view.removeFromSuperview()
                previous.removeFromParent()
            }
            let page = pages[tab] ?? make()
            pages[tab] = page
            active = tab
            addChild(page)
            page.view.frame = view.bounds
            page.view.autoresizingMask = [.width, .height]
            view.addSubview(page.view)
            view.window?.makeFirstResponder(page.view)
        }
    }

    func makeNSViewController(context: Context) -> Container { Container() }

    func updateNSViewController(_ controller: Container, context: Context) {
        controller.select(tab) {
            switch tab {
            case .midi:
                NSHostingController(rootView: MIDIEditorView(handoff: handoff)
                    .environment(\.workspaceProjectActions, $projectActions))
            case .autoMaster: NSHostingController(rootView: AutoMasterView(handoff: handoff))
            case .compare: NSHostingController(rootView: ContentView())
            case .master: NSHostingController(rootView: MasteringView())
            }
        }
    }
}

// Publish the editor's menu actions to the window scene across the hosting boundary.
private struct WorkspaceProjectKey: EnvironmentKey {
    static var defaultValue: Binding<ProjectActions?>? { nil }
}

private extension EnvironmentValues {
    var workspaceProjectActions: Binding<ProjectActions?>? {
        get { self[WorkspaceProjectKey.self] }
        set { self[WorkspaceProjectKey.self] = newValue }
    }
}

struct WorkspaceProjectBridge: View {
    let actions: ProjectActions?
    @Environment(\.workspaceProjectActions) private var destination

    var body: some View {
        Color.clear.allowsHitTesting(false)
            .onChange(of: [actions != nil, actions?.previous != nil], initial: true) { _, _ in
                destination?.wrappedValue = actions
            }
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
