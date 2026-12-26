import AVFoundation
import CoreAudioKit
import SwiftUI
import os

struct HostedEffect: Codable, Equatable, Sendable {
    struct Component: Codable, Hashable, Sendable {
        let subtype: UInt32
        let manufacturer: UInt32
        let name: String

        var description: AudioComponentDescription {
            AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: subtype,
                                      componentManufacturer: manufacturer, componentFlags: 0, componentFlagsMask: 0)
        }

        var valid: Bool { subtype != 0 && manufacturer != 0 && !name.isEmpty && name.utf8.count <= 1024 }

        static func discover() -> [Self] {
            let filter = Self(subtype: 0, manufacturer: 0, name: "").description
            return AVAudioUnitComponentManager.shared().components(matching: filter).compactMap { component -> Self? in
                let key = component.audioComponentDescription
                guard component.isSandboxSafe, component.passesAUVal,
                      key.componentManufacturer != 0x52736e61,
                      component.supportsNumberInputChannels(2, outputChannels: 2) else { return nil }
                return Self(subtype: key.componentSubType, manufacturer: key.componentManufacturer, name: component.name)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    var component: Component
    var state: Data?
    var bypassed = false

    enum Failure: LocalizedError {
        case unavailable(String), invalid, unsupported
        var errorDescription: String? {
            switch self {
            case .unavailable(let name): "Could not load \(name). Install the effect, bypass it or remove it in the mixer."
            case .invalid: "Could not save or restore the Audio Unit settings."
            case .unsupported: "This insert requires a stereo effect with a single input and output."
            }
        }
    }

    private var dictionary: [String: Any]? {
        guard let state, state.count <= 4_194_304,
              let object = try? PropertyListSerialization.propertyList(from: state, options: .init(), format: nil)
                as? [String: Any] else { return nil }
        for (key, expected) in [("manufacturer", component.manufacturer), ("subtype", component.subtype),
                                ("type", kAudioUnitType_Effect)] {
            if let value = object[key], (value as? NSNumber)?.uint32Value != expected { return nil }
        }
        return object
    }

    var valid: Bool { component.valid && (state == nil || dictionary != nil) }

    func snapshot(_ unit: AVAudioUnitEffect) throws -> Self {
        guard let values = unit.auAudioUnit.fullStateForDocument ?? unit.auAudioUnit.fullState else {
            throw Failure.invalid
        }
        var result = self
        result.state = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        guard result.valid else { throw Failure.invalid }
        return result
    }

    func restore(_ unit: AVAudioUnitEffect) {
        if let dictionary { unit.auAudioUnit.fullStateForDocument = dictionary }
        unit.bypass = bypassed
    }

    private func check() throws {
        guard valid else { throw Failure.invalid }
        guard AVAudioUnitComponentManager.shared().components(matching: component.description).contains(where: {
            $0.isSandboxSafe && $0.passesAUVal && $0.supportsNumberInputChannels(2, outputChannels: 2)
                && $0.audioComponentDescription.componentManufacturer != 0x52736e61
        }) else { throw Failure.unavailable(component.name) }
    }

    func load() async throws -> AVAudioUnitEffect {
        try check()
        let node = try await AVAudioUnit.instantiate(with: component.description, options: [])
        return try configure(node)
    }

    private func configure(_ node: AVAudioUnit?) throws -> AVAudioUnitEffect {
        guard let unit = node as? AVAudioUnitEffect else { throw Failure.unavailable(component.name) }
        guard unit.numberOfInputs == 1, unit.numberOfOutputs == 1 else { throw Failure.unsupported }
        restore(unit)
        return unit
    }

    // The transport builds its graph synchronously, before rendering starts.
    // Limit the wait if a component's service fails to respond.
    fileprivate func loadForGraph() throws -> AVAudioUnitEffect {
        try check()
        let ready = DispatchSemaphore(value: 0)
        let loaded = OSAllocatedUnfairLock<AVAudioUnit?>(initialState: nil)
        AVAudioUnit.instantiate(with: component.description, options: []) { node, _ in
            loaded.withLock { $0 = node }
            ready.signal()
        }
        guard ready.wait(timeout: .now() + 4) == .success else { throw Failure.unavailable(component.name) }
        return try configure(loaded.withLock { $0 })
    }
}

final class HostedInsert {
    let input: AVAudioNode
    private let output: AVAudioMixerNode
    private let format: AVAudioFormat?
    private var effect: AVAudioUnitEffect?
    private var current: HostedEffect?
    private(set) var issue: Error?

    init(engine: AVAudioEngine, output: AVAudioMixerNode, format: AVAudioFormat?, input: AVAudioNode = AVAudioMixerNode()) {
        self.input = input
        self.output = output
        self.format = format
        engine.attach(input)
        engine.connect(input, to: output, format: format)
    }

    func update(_ settings: HostedEffect?) {
        guard current != settings, let engine = input.engine else { return }
        issue = nil
        defer { current = settings }
        if let settings, let effect, settings.component == current?.component {
            settings.restore(effect)
            return
        }
        if let effect {
            engine.detach(effect)
            self.effect = nil
            engine.connect(input, to: output, format: format)
        }
        guard let settings, !settings.bypassed else { return }
        do {
            let unit = try settings.loadForGraph()
            engine.attach(unit)
            engine.connect(unit, to: output, format: format)
            engine.connect(input, to: unit, format: format)
            effect = unit
        } catch { issue = error }
    }

    func detach() {
        guard let engine = input.engine else { return }
        if let effect { engine.detach(effect) }
        engine.detach(input)
    }
}

struct HostedEffectPicker: View {
    @Binding var value: ChannelEQ?
    @State private var choices: [HostedEffect.Component]?
    @State private var loading = false
    @State private var failure: String?
    @State private var editor: Editor?

    private struct Editor: Identifiable {
        let id = UUID()
        let unit: AVAudioUnitEffect
        let settings: HostedEffect
    }

    private func set(_ effect: HostedEffect?) {
        var eq = value ?? ChannelEQ()
        eq.audioUnit = effect
        value = eq == ChannelEQ() ? nil : eq
        failure = nil
    }

    private func open(_ settings: HostedEffect) {
        loading = true
        failure = nil
        Task {
            defer { loading = false }
            do {
                let unit = try await settings.load()
                editor = Editor(unit: unit, settings: settings)
            } catch { failure = error.localizedDescription }
        }
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Audio Unit").font(.headline)
                Spacer()
                if loading { ProgressView().controlSize(.mini) }
                Menu {
                    ForEach(choices ?? [], id: \.self) { item in
                        Button(item.name) { open(HostedEffect(component: item)) }
                    }
                } label: {
                    Text(value?.audioUnit?.component.name ?? (choices == nil ? "Scanning…" : "Choose effect…"))
                        .lineLimit(1)
                }.disabled(choices?.isEmpty != false)
            }
            if let effect = value?.audioUnit {
                HStack {
                    Button(effect.bypassed ? "Enable" : "Bypass") {
                        var next = effect
                        next.bypassed.toggle()
                        set(next)
                    }
                    Button("Edit…") { open(effect) }
                    Spacer()
                    Button("Remove") { set(nil) }
                }
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if choices?.isEmpty == true {
                Text("No compatible stereo effects found.").font(.caption)
            }
        }
        .disabled(loading)
        .task { choices = await Task.detached { HostedEffect.Component.discover() }.value }
        .sheet(item: $editor) { edit in
            EffectEditor(unit: edit.unit, settings: edit.settings, save: set)
        }
    }
}

private struct EffectEditor: View {
    let unit: AVAudioUnitEffect
    let settings: HostedEffect
    let save: (HostedEffect) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?
    @State private var controller: NSViewController?

    var body: some View {
        VStack {
            HStack {
                Text(settings.component.name).font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    do {
                        save(try settings.snapshot(unit))
                        dismiss()
                    } catch { failure = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
            if let failure { Text(failure).foregroundStyle(.orange) }
            if let controller {
                ScrollView([.horizontal, .vertical]) {
                    EffectInterface(controller: controller)
                        .frame(width: max(320, controller.view.frame.width),
                               height: max(200, controller.view.frame.height))
                }
            } else { ProgressView() }
        }
        .padding().frame(width: 680, height: 460)
        .task {
            if let custom = await unit.auAudioUnit.requestViewController() {
                controller = custom
            } else {
                let standard = NSViewController()
                if #available(macOS 27, *) {
                    standard.view = unit.withAudioUnit { AUGenericView(audioUnit: $0) }
                } else {
                    standard.view = AUGenericView(audioUnit: unit.audioUnit)
                }
                controller = standard
            }
        }
    }
}

private struct EffectInterface: NSViewControllerRepresentable {
    let controller: NSViewController
    func makeNSViewController(context: Context) -> NSViewController { controller }
    func updateNSViewController(_ controller: NSViewController, context: Context) {}
}
