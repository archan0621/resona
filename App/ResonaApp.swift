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
        .commands { ProjectCommands() }
    }
}

private struct ResonaWorkspace: View {
    @StateObject private var handoff = MasterHandoff()

    var body: some View {
        TabView(selection: $handoff.tab) {
            MIDIEditorView(handoff: handoff)
                .tabItem { Label("MIDI", systemImage: "pianokeys") }.tag(MasterHandoff.Tab.midi)
            AutoMasterView(handoff: handoff)
                .tabItem { Label("Auto Master", systemImage: "waveform.path") }.tag(MasterHandoff.Tab.autoMaster)
            ContentView()
                .tabItem { Label("Compare", systemImage: "arrow.left.arrow.right") }.tag(MasterHandoff.Tab.compare)
            MasteringView()
                .tabItem { Label("Master", systemImage: "slider.horizontal.3") }.tag(MasterHandoff.Tab.master)
        }
        .frame(minWidth: 740, minHeight: 460)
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
