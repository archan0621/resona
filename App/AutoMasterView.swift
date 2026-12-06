import Combine
import SwiftUI
import UniformTypeIdentifiers

struct AutoMasterView: View {
    @State private var source: WavSelection?
    @State private var session: FactoryAudition?
    @State private var selected: FactoryPreset?
    @State private var hearingOriginal = true
    @State private var matchLoudness = true
    @State private var work: String?
    @State private var renderProgress: Int?
    @State private var scrubPosition: Double?
    @State private var resumeAfterScrub = false
    @State private var error: String?
    @State private var savedMessage: String?
    @State private var isExporting = false
    @State private var exportItem: MasteredWav?
    @State private var exportName = ""
    @StateObject private var transport = AuditionTransport()
    private let timer = Timer.publish(every: 0.12, on: .main, in: .common).autoconnect()

    private var previews: [FactoryPreset: FactoryPreview] { session?.previews ?? [:] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Auto Master")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)

                WavInput(title: "Source WAV", selection: $source) { reset() }
                    .disabled(work != nil || isExporting)

                if let renderProgress {
                    let total = FactoryPreset.allCases.count
                    ProgressView(value: Double(renderProgress), total: Double(total)) {
                        Text("Preparing presets \(renderProgress) / \(total)")
                    }
                } else if let work {
                    ProgressView(work)
                }

                if session != nil {
                    audition
                    presets
                    if let selected, let preview = previews[selected] {
                        result(selected, preview)
                    }
                }

                if let savedMessage {
                    Label(savedMessage, systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    if let source, session == nil, work == nil {
                        Button("Retry") { analyze(source) }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .onChange(of: source?.loadID) { _, _ in
            if let source { analyze(source) }
        }
        .onChange(of: matchLoudness) { _, _ in updatePlaybackLevel() }
        .onReceive(timer) { _ in transport.update() }
        .onDisappear {
            transport.pause()
            resumeAfterScrub = false
            scrubPosition = nil
        }
        .fileExporter(isPresented: $isExporting, item: exportItem, contentTypes: [.wav],
                      defaultFilename: exportName) { result in
            exportItem = nil
            switch result {
            case .success(let url): savedMessage = "Saved \(url.lastPathComponent)"
            case .failure(let failure): error = failure.localizedDescription
            }
        } onCancellation: {
            exportItem = nil
        }
    }

    private var audition: some View {
        GroupBox("Listen") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        togglePlayback()
                    } label: {
                        Image(systemName: transport.isPlaying ? "pause.fill" : "play.fill")
                            .frame(width: 18)
                    }
                    .accessibilityLabel(transport.isPlaying ? "Pause" : "Play")
                    .disabled(transport.duration <= 0 || scrubPosition != nil)

                    Slider(value: Binding(
                        get: { scrubPosition ?? transport.position },
                        set: { time in
                            if scrubPosition != nil {
                                scrubPosition = time
                            } else {
                                seek(time)
                            }
                        }
                    ), in: 0...max(0.001, transport.duration), onEditingChanged: scrub)
                        .accessibilityLabel("Playback position")
                        .disabled(transport.duration <= 0)
                    Text("\(clock(scrubPosition ?? transport.position)) / \(clock(transport.duration))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 12) {
                    let master = selected == .switchTest ? session?.recommended : selected
                    Button("Original") { listenOriginal() }
                        .tint(hearingOriginal ? .accentColor : nil)
                        .accessibilityAddTraits(hearingOriginal ? .isSelected : [])
                    Button(master?.title ?? "Master") {
                        if let master { choose(master) }
                    }
                    .tint(!hearingOriginal && selected == master ? .accentColor : nil)
                    .accessibilityAddTraits(!hearingOriginal && selected == master ? .isSelected : [])
                    .disabled(master == nil)
                    Button("Switch Test") { choose(.switchTest) }
                        .tint(!hearingOriginal && selected == .switchTest ? .accentColor : nil)
                        .accessibilityAddTraits(!hearingOriginal && selected == .switchTest ? .isSelected : [])
                        .help(FactoryPreset.switchTest.description)
                    Text(hearingOriginal ? "Listening to original" : "Listening to \(selected?.title ?? "master")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle("Match loudness", isOn: $matchLoudness)
                        .toggleStyle(.checkbox)
                }
            }
            .padding(6)
        }
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Presets").font(.headline)
                Spacer()
                if let recommended = session?.recommended {
                    Button("Recommended · \(recommended.title)") { choose(recommended) }
                        .disabled(work != nil || isExporting)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 178), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(FactoryPreset.masteringPresets) { preset in
                    Button {
                        choose(preset)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(preset.title).font(.headline)
                            Text(preset.description).font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                        .background(preset == selected ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected == preset ? .isSelected : [])
                    .disabled(work != nil || isExporting)
                }
            }
        }
    }

    private func result(_ preset: FactoryPreset, _ preview: FactoryPreview) -> some View {
        GroupBox(preset.title + " · Rendered WAV") {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(reading(preview.loudness, "LUFS")) · \(reading(preview.truePeak, "dBTP")) peak · \(reading(preview.range, "LU")) loudness range")
                    .monospacedDigit()
                let summary = processingSummary(preview)
                if !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if preset == .switchTest {
                    Text(preset.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button("Export \(preset.title) WAV…") { export(preset, preview) }
                        .buttonStyle(.borderedProminent)
                        .disabled(work != nil || isExporting)
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func reset() {
        transport.reset()
        selected = nil
        session = nil
        hearingOriginal = true
        error = nil
        savedMessage = nil
        scrubPosition = nil
        resumeAfterScrub = false
    }

    private func analyze(_ input: WavSelection) {
        error = nil
        work = "Analyzing source WAV…"
        Task {
            defer {
                renderProgress = nil
                work = nil
            }
            do {
                let pcmBytes = input.info.sampleCount * Int64(input.info.channelCount) * 4
                let prepared = try await NativeAudioJobs.shared.run {
                    try await FactoryAudition.prepare(source: input.url, estimatedPCMBytes: pcmBytes) { count in
                        renderProgress = count
                    }
                }
                renderProgress = nil
                work = "Preparing synchronized playback…"
                try await transport.prepare(source: input.url, previews: prepared.previews)
                session = prepared
                choose(prepared.recommended)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func choose(_ preset: FactoryPreset) {
        guard let preview = previews[preset] else { return }
        error = nil
        savedMessage = nil
        selected = preset
        hearingOriginal = false
        transport.select(.preset(preset), level: playbackLevel(preview.loudness))
    }

    private func listenOriginal() {
        guard let session else { return }
        hearingOriginal = true
        transport.select(.original, level: playbackLevel(session.sourceLoudness))
    }

    private func togglePlayback() {
        do {
            try transport.toggle()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func seek(_ time: Double) {
        do {
            try transport.seek(time)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func scrub(_ editing: Bool) {
        if editing {
            resumeAfterScrub = transport.isPlaying
            transport.pause()
            scrubPosition = transport.position
        } else if let time = scrubPosition {
            scrubPosition = nil
            seek(time)
            if resumeAfterScrub && time < transport.duration {
                togglePlayback()
            }
            resumeAfterScrub = false
        }
    }

    private func playbackLevel(_ lufs: Double) -> Float {
        guard matchLoudness, let session else { return 1 }
        let target = min(session.sourceLoudness, FactoryPreset.masteringPresets.compactMap { previews[$0]?.loudness }.min()
                         ?? session.sourceLoudness)
        return Float(pow(10, min(0, target - lufs) / 20))
    }

    private func updatePlaybackLevel() {
        let loudness = hearingOriginal ? session?.sourceLoudness : selected.flatMap { previews[$0]?.loudness }
        if let loudness { transport.setLevel(playbackLevel(loudness)) }
    }

    private func export(_ preset: FactoryPreset, _ preview: FactoryPreview) {
        guard let source, let session else { return }
        work = "Preparing WAV…"
        Task {
            defer { work = nil }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try withExtendedLifetime(session) { try Data(contentsOf: preview.url, options: .alwaysMapped) }
                }.value
                exportName = source.url.deletingPathExtension().lastPathComponent + " - " + preset.title + ".wav"
                exportItem = MasteredWav(data: data)
                isExporting = true
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func processingSummary(_ preview: FactoryPreview) -> String {
        var readings: [String] = []
        if preview.quietLift > 0.1 { readings.append("Quiet lift up to \(reading(preview.quietLift, "dB"))") }
        if preview.lowCut > 0.1 { readings.append("Momentary low-mid cut \(reading(preview.lowCut, "dB"))") }
        if preview.highCut > 0.1 { readings.append("Momentary high cut \(reading(preview.highCut, "dB"))") }
        if preview.sideScale != 1 { readings.append("High-frequency side \(reading(preview.sideScale * 100, "%"))") }
        if preview.peakReduction > 0.1 { readings.append("Peak limiting up to \(reading(preview.peakReduction, "dB"))") }
        return readings.joined(separator: " · ")
    }

    private func reading(_ value: Double, _ unit: String) -> String {
        value.isFinite ? value.formatted(.number.precision(.fractionLength(1))) + " " + unit : "—"
    }

    private func clock(_ duration: Double) -> String {
        let seconds = Int(max(0, duration))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
