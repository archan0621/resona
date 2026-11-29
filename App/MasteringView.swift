import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

struct MasteringView: View {
    @AppStorage(MasteringPresetLibrary.storageKey) private var savedData = Data()
    @State private var preset = MasteringPreset()
    @State private var source: WavSelection?
    @State private var isRendering = false
    @State private var isExporting = false
    @State private var exportItem: MasteredWav?
    @State private var exportName = ""
    @State private var errorMessage: String?
    @State private var status: String?
    @FocusState private var editing: MasteringField?

    private var savedPresets: [MasteringPreset] {
        (try? MasteringPresetLibrary.load(savedData)) ?? []
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Master a WAV")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)

                WavInput(title: "Source WAV", selection: $source) { clearFeedback() }
                    .disabled(isRendering)

                VStack(alignment: .leading, spacing: 14) {
                    presetControls
                    eqControls
                    dynamicsControls
                    if let curve = preset.gainCurve {
                        gainCurveReadings(curve)
                    }
                }
                .disabled(isRendering)

                HStack(spacing: 12) {
                    Button("Master & Export WAV…") { export() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(source == nil || isRendering || isExporting)

                    if isRendering {
                        ProgressView("Mastering WAV…")
                            .controlSize(.small)
                    }
                }

                if let status {
                    Label(status, systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
            }
            .padding(28)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .fileExporter(isPresented: $isExporting, item: exportItem,
                      contentTypes: [.wav], defaultFilename: exportName) { result in
            exportItem = nil
            switch result {
            case .success(let url):
                status = "Saved \(url.lastPathComponent)"
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        } onCancellation: {
            exportItem = nil
        }
    }

    private var presetControls: some View {
        GroupBox("Preset") {
            HStack(spacing: 12) {
                TextField("Preset name", text: $preset.name)
                    .textFieldStyle(.roundedBorder)
                    .focused($editing, equals: .name)
                Button("Save Preset") { save() }
                    .disabled(preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Menu("Load Preset") {
                    ForEach(savedPresets, id: \.name) { saved in
                        Button(saved.name) {
                            editing = nil
                            preset = saved
                            clearFeedback()
                        }
                    }
                }
                .fixedSize()
                .disabled(savedPresets.isEmpty)
            }
            .padding(6)
        }
    }

    private var eqControls: some View {
        GroupBox("Equalizer") {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                    Text("Frequency (Hz)")
                    Text("Gain (dB)")
                    Text("Q")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                GridRow {
                    Text("Low shelf")
                    numberField("Low shelf frequency", .lowFrequency, $preset.lowFrequency)
                    numberField("Low shelf gain", .lowGain, $preset.lowGain)
                }
                GridRow {
                    Text("Mid bell")
                    numberField("Mid frequency", .midFrequency, $preset.midFrequency)
                    numberField("Mid gain", .midGain, $preset.midGain)
                    numberField("Mid Q", .midQ, $preset.midQ)
                }
                GridRow {
                    Text("High shelf")
                    numberField("High shelf frequency", .highFrequency, $preset.highFrequency)
                    numberField("High shelf gain", .highGain, $preset.highGain)
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var dynamicsControls: some View {
        HStack(alignment: .top, spacing: 12) {
            GroupBox(preset.gainCurve == nil ? "Compressor" : "Dynamics") {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    GridRow {
                        Text("Threshold (dBFS)")
                        numberField("Threshold", .threshold, $preset.threshold)
                        Text("Ratio (:1)")
                        numberField("Ratio", .ratio, $preset.ratio)
                    }
                    GridRow {
                        Text("Attack (ms)")
                        numberField("Attack", .attack, $preset.attackMs)
                        Text("Release (ms)")
                        numberField("Release", .release, $preset.releaseMs)
                    }
                }
                .help(preset.gainCurve == nil
                      ? "Compressor settings"
                      : "Attack and release also control the level-dependent gain curve.")
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("Output") {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    GridRow {
                        Text("Gain (dB)")
                        numberField("Output gain", .outputGain, $preset.outputGain)
                    }
                    GridRow {
                        Text("Peak ceiling (dBFS)")
                        numberField("Peak ceiling", .ceiling, $preset.ceiling)
                    }
                    GridRow {
                        Text("Stereo width (%)")
                        numberField("Stereo width", .stereoWidth, $preset.widthPercent)
                    }
                }
                .padding(6)
            }
        }
    }

    private func numberField(_ label: String, _ field: MasteringField, _ value: Binding<Double>) -> some View {
        TextField(label, value: value, format: .number.precision(.fractionLength(0...2)))
            .labelsHidden()
            .accessibilityLabel(label)
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: 78)
            .focused($editing, equals: field)
    }

    private func gainCurveReadings(_ curve: [MasteringPreset.GainPoint]) -> some View {
        GroupBox("Level-dependent gain") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 12)], alignment: .leading, spacing: 10) {
                ForEach(curve) { point in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(point.input, format: .number.precision(.fractionLength(1))) dBFS in")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("\(point.gain, format: .number.sign(strategy: .always(includingZero: false)).precision(.fractionLength(1))) dB")
                            .font(.callout.weight(.semibold).monospacedDigit())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(6)
        }
    }

    private func clearFeedback() {
        errorMessage = nil
        status = nil
    }

    private func save() {
        editing = nil
        clearFeedback()
        let name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let validationError = preset.validationError {
            errorMessage = validationError
            return
        }

        preset.name = name
        do {
            savedData = try MasteringPresetLibrary.save(preset, in: savedData, replaceExisting: true)
            status = "Saved preset “\(name)”"
        } catch {
            errorMessage = "Couldn’t save the preset."
        }
    }

    private func export() {
        guard let source = source?.url else { return }
        editing = nil
        clearFeedback()
        let settings = preset
        if let validationError = settings.validationError {
            errorMessage = validationError
            return
        }

        isRendering = true
        Task {
            defer { isRendering = false }
            do {
                let data = try await NativeAudioJobs.shared.run {
                    try await Task.detached(priority: .userInitiated) {
                        let directory = FileManager.default.temporaryDirectory
                        let output = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
                        defer { try? FileManager.default.removeItem(at: output) }
                        try settings.render(source: source, output: output)
                        return try Data(contentsOf: output, options: .alwaysMapped)
                    }.value
                }

                exportName = source.deletingPathExtension().lastPathComponent + " - Mastered.wav"
                exportItem = MasteredWav(data: data)
                isExporting = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private enum MasteringField: Hashable {
        case name, lowFrequency, lowGain, midFrequency, midGain, midQ, highFrequency, highGain
        case threshold, ratio, attack, release, outputGain, ceiling, stereoWidth
    }
}

struct MasteredWav: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .wav) { $0.data }
    }
}
