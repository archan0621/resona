import Combine
import SwiftUI
import UniformTypeIdentifiers

struct AutoMasterView: View {
    @ObservedObject var handoff: MasterHandoff
    @State private var projectID: UUID?
    @State private var visible = false
    @State private var meters: AuditionReading?
    @State private var monoCheck = false
    @State private var source: MasterSource?
    @State private var session: FactoryAudition?
    @State private var mix = MasterComparison()
    @State private var settings = FactorySettings()
    @State private var work: String?
    @State private var renderProgress: Int?
    @State private var job: Task<Void, Never>?
    @State private var error: String?
    @State private var savedMessage: String?
    @State private var isPicking = false
    @State private var isTargeted = false
    @State private var isExporting = false
    @State private var exportItem: MasteredWav?
    @State private var exportName = ""
    @StateObject private var transport = AuditionTransport()
    private let timer = Timer.publish(every: 1 / 30, on: .main, in: .common).autoconnect()
    private let mint = Color(red: 0.35, green: 0.89, blue: 0.78)
    private let surface = Color(red: 0.075, green: 0.087, blue: 0.111)
    private let panel = Color(red: 0.116, green: 0.132, blue: 0.163)
    private var pending: Bool { session.map { settings != $0.settings } ?? false }
    private var busy: Bool { work != nil || isExporting }
    private var blind: Bool { mix.blind != nil }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if work != nil { progress }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).textSelection(.enabled)
                    } else if let savedMessage {
                        Label(savedMessage, systemImage: "checkmark.circle").foregroundStyle(mint)
                    }
                    if let session, let source {
                        monitor(source.waveform)
                        if let pair = mix.blind {
                            blindPanel(pair)
                        } else if let preview = session.previews[mix.master] {
                            controls(session, preview, width: proxy.size.width)
                        }
                    } else if work == nil {
                        dropZone
                    }
                }
                .padding(22)
                .frame(maxWidth: 1440)
                .frame(maxWidth: .infinity)
            }
        }
        .background(surface)
        .environment(\.colorScheme, .dark)
        .tint(mint)
        .overlay { if isTargeted && !busy && !blind { RoundedRectangle(cornerRadius: 10).stroke(mint, lineWidth: 3) } }
        .dropDestination(for: URL.self) { urls, _ in
            guard !busy, !blind, urls.count == 1, let url = urls.first, url.isFileURL else { return false }
            render(.file(url))
            return true
        } isTargeted: { isTargeted = $0 }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.wav]) { result in
            switch result {
            case .success(let url): render(.file(url))
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .onReceive(timer) { _ in
            if transport.isPlaying {
                transport.update()
                if let reading = transport.readMeters() { meters = reading }
            }
        }
        .onChange(of: transport.isPlaying) { if !transport.isPlaying { meters = nil } }
        .onAppear {
            visible = true
            receiveMix()
        }
        .onChange(of: handoff.incoming?.id) { receiveMix() }
        .onDisappear {
            visible = false
            transport.pause()
            updateAvailability()
        }
        .fileExporter(isPresented: $isExporting, item: exportItem, contentTypes: [.wav],
                      defaultFilename: exportName) { result in
            exportItem = nil
            switch result {
            case .success(let url): savedMessage = "Saved \(url.lastPathComponent)"
            case .failure(let failure): error = failure.localizedDescription
            }
        } onCancellation: { exportItem = nil }
        .onChange(of: isExporting) { updateAvailability() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.path").font(.title2).foregroundStyle(mint)
            Text("Auto Master").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let source {
                Divider().frame(height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.url.lastPathComponent).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                    let info = source.info
                    Text("\(info.sampleRate / 1_000, format: .number) kHz  ·  \(info.bitsPerSample)-bit  ·  \(info.channelCount == 1 ? "Mono" : "Stereo")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Replace WAV…") { isPicking = true }.disabled(busy || blind)
                if !blind, let preview = session?.previews[mix.master] {
                    Button { export(mix.master, preview) } label: {
                        Label("Export \(mix.master.title)…", systemImage: "square.and.arrow.up")
                            .fontWeight(.semibold).foregroundStyle(surface)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(busy || pending)
                    .help("Export the full 24-bit master at its rendered level. Loop and monitor gain are ignored.")
                }
            }
        }
        .frame(minHeight: 36)
    }

    private var dropZone: some View {
        VStack(spacing: 16) {
            Spacer()
            HStack(spacing: 4) {
                ForEach(0..<49, id: \.self) { i in
                    let x = Double(i) / 48
                    let size = sin(.pi * x) * (0.4 + 0.6 * abs(sin(x * 15) * cos(x * 31)))
                    Capsule().fill(mint.opacity(0.5 + size * 0.5)).frame(width: 3, height: 5 + 80 * size)
                }
            }.accessibilityHidden(true)
            Text("Drop a WAV here").font(.title.bold())
            Text("Compare ten masters at matched loudness, then fine-tune your favorite.")
                .foregroundStyle(.secondary)
            Button("Choose WAV…") { isPicking = true }
                .accessibilityLabel("Choose Source WAV")
                .buttonStyle(.borderedProminent).foregroundStyle(surface).controlSize(.large)
            Button("Go to MIDI → Export → Send to Auto Master…") { handoff.tab = .midi }
                .buttonStyle(.link)
            Text("Mono or stereo   ·   8–192 kHz   ·   24-bit WAV output")
                .foregroundStyle(.secondary).font(.caption)
            Spacer()
        }
        .frame(maxWidth: .infinity, minHeight: 340)
        .background(panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(mint.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [6, 5])) }
    }

    private var progress: some View {
        HStack(spacing: 12) {
            if let count = renderProgress {
                let total = FactoryPreset.allCases.count
                Text("Rendering \(count) / \(total)").monospacedDigit()
                ProgressView(value: Double(count), total: Double(total))
            } else {
                ProgressView().controlSize(.small)
                Text(work ?? "")
                Spacer()
            }
            if let job {
                Button("Cancel") {
                    job.cancel()
                    renderProgress = nil
                    work = "Stopping after current renders…"
                }.disabled(job.isCancelled)
            }
        }
    }

    private func monitor(_ data: MasterWaveformData) -> some View {
        VStack(spacing: 10) {
            MasterWaveform(data: data, position: transport.position, loop: transport.loopRange,
                            seek: seek, selectLoop: setLoop)
                .frame(height: 112)
            HStack(spacing: 10) {
                Button { playback { try transport.toggle() } } label: {
                    Image(systemName: transport.isPlaying ? "pause.fill" : "play.fill").frame(width: 19, height: 19)
                }
                .accessibilityLabel(transport.isPlaying ? "Pause" : "Play")
                .keyboardShortcut(.space, modifiers: [])
                Text("\(clock(transport.position)) / \(clock(data.duration))")
                    .monospacedDigit().foregroundStyle(.secondary)
                Button { setLoop(transport.loopRange == nil ? data.focus : nil) } label: {
                    Label(transport.loopRange == nil ? "Focus loop" : "Clear loop", systemImage: "repeat")
                        .foregroundStyle(transport.loopRange == nil ? Color.primary : .orange)
                }
                .help("Loop a sustained high-energy passage, or drag across the waveform to choose a range")
                Spacer(minLength: 0)
                if blind {
                    Label(monoCheck ? "Level matched · Mono" : "Level matched", systemImage: "checkmark").foregroundStyle(mint)
                } else {
                    monitorButtons
                }
            }
            if let pair = mix.revealed {
                HStack {
                    Text("A   \(pair.a.title)      B   \(pair.b.title)")
                    Spacer()
                    Button("Dismiss") { mix.dismissReveal() }
                }.font(.callout).foregroundStyle(mint)
            }
        }
        .padding(12).background(panel, in: RoundedRectangle(cornerRadius: 10))
    }

    private var monitorButtons: some View {
        Group {
            auditionButton("Original", active: mix.listening == .original, key: "a", useB: false)
            auditionButton(mix.master.title, active: mix.listening == .preset(mix.master), key: "b", useB: true)
            Toggle("Match loudness", isOn: $mix.matchLoudness).toggleStyle(.checkbox)
                .onChange(of: mix.matchLoudness) { syncMonitor() }
            Menu {
                Button("Blind A/B with Original") { compare(with: .original) }
                Menu("Blind A/B with Preset") {
                    ForEach(FactoryPreset.masteringPresets.filter { $0 != mix.master }) { preset in
                        Button(preset.title) { compare(with: .preset(preset)) }
                    }
                }
                Divider()
                Button("Switch Test") { choose(.switchTest) }
            } label: { Label("Compare", systemImage: "ear") }
            .fixedSize().disabled(busy || pending)
        }
    }

    private func auditionButton(_ title: String, active: Bool, key: KeyEquivalent, useB: Bool) -> some View {
        Button {
            mix.listenToB(useB)
            syncMonitor()
        } label: {
            Text(title).fontWeight(.semibold).padding(.horizontal, 10).frame(minHeight: 26)
                .foregroundStyle(active ? surface : .primary)
                .background(active ? mint : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).keyboardShortcut(key, modifiers: [])
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func blindPanel(_ pair: MasterComparison.Pair) -> some View {
        VStack(spacing: 16) {
            Text("Blind A/B").font(.title2.bold())
            Text("Switch with A and B. Select your favorite before revealing the names.").foregroundStyle(.secondary)
            HStack(spacing: 16) {
                auditionButton("A", active: mix.listening == pair.a, key: "a", useB: false)
                auditionButton("B", active: mix.listening == pair.b, key: "b", useB: true)
                Button("Reveal") { mix.reveal(); syncMonitor() }.controlSize(.large)
            }
            Text("Picking a preset makes it the export choice. Picking the original keeps the previous master.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(32).frame(maxWidth: .infinity)
        .background(panel, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func controls(_ session: FactoryAudition, _ preview: FactoryPreview, width: CGFloat) -> some View {
        if width >= 1180 {
            HStack(alignment: .top, spacing: 14) {
                styles(session, columns: 2)
                tone.frame(width: min(395, width * 0.3))
                output(session, preview).frame(width: min(362, width * 0.275))
            }
        } else {
            HStack(alignment: .top, spacing: 14) {
                tone.frame(maxWidth: .infinity)
                output(session, preview).frame(maxWidth: .infinity)
            }
            styles(session, columns: width >= 950 ? 4 : 3)
        }
    }

    @ViewBuilder private var tone: some View {
        if let source {
            let stereo = source.info.channelCount == 2
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Tone & stereo").font(.headline)
                    Spacer()
                    Text(transport.isPlaying ? "Live spectrum" : "Play for spectrum")
                        .font(.caption).foregroundStyle(.secondary)
                }
                MasterToneView(settings: $settings, rate: Int(source.info.sampleRate),
                               stereo: stereo, spectrum: meters?.spectrum ?? [])
                    .disabled(busy)
                if stereo {
                    Divider()
                    HStack(spacing: 8) {
                        Text("Correlation").font(.callout)
                        let correlation = meters?.correlation
                        GeometryReader { geometry in
                            ZStack {
                                Capsule().fill(.white.opacity(0.12)).frame(height: 4)
                                Rectangle().fill(.secondary).frame(width: 1, height: 10)
                                if let correlation {
                                    Circle().fill(correlation < 0 ? Color.orange : mint)
                                        .frame(width: 8, height: 8)
                                        .offset(x: correlation * max(0, geometry.size.width - 8) / 2)
                                }
                            }.frame(height: geometry.size.height)
                        }.frame(height: 16)
                        Text(correlation.map { String(format: "%+.2f", $0) } ?? "—")
                            .font(.caption.monospacedDigit()).frame(width: 43, alignment: .trailing)
                            .foregroundStyle((correlation ?? 0) < 0 ? Color.orange : mint)
                            .accessibilityLabel("Stereo correlation")
                    }
                    .help("L/R correlation before mono monitoring. Negative values indicate cancellation in mono.")
                    Toggle("Monitor in mono", isOn: $monoCheck)
                        .toggleStyle(.checkbox)
                        .onChange(of: monoCheck) { transport.setMono(monoCheck) }
                        .help("Check the sum of left and right. This does not change the export.")
                }
            }
            .controlSize(.small)
            .padding(16).background(panel, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func styles(_ session: FactoryAudition, columns: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sound").font(.headline)
                Spacer()
                Button { choose(session.recommended) } label: {
                    Label("Recommended · " + session.recommended.title, systemImage: "sparkles")
                        .foregroundStyle(mint)
                }.buttonStyle(.plain)
            }
            Text(session.recommendationReason).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                ForEach(FactoryPreset.masteringPresets) { preset in
                    presetButton(preset)
                }
            }
            if mix.listening == .preset(.switchTest) {
                Label("Switch test playing. Select a master or Original to return.", systemImage: "speaker.wave.2")
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
        .background(panel, in: RoundedRectangle(cornerRadius: 10))
    }

    private func presetButton(_ preset: FactoryPreset) -> some View {
        let selected = mix.master == preset
        let active = mix.listening == .preset(preset)
        let shape = RoundedRectangle(cornerRadius: 7)
        return Button { choose(preset) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(systemName: preset.icon).frame(width: 16)
                    Text(preset.title).fontWeight(.semibold)
                    Spacer()
                    if active { Image(systemName: "speaker.wave.2.fill").font(.caption) }
                }.foregroundStyle(selected ? mint : .primary)
                Text(preset.description).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 11).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
            .background(selected ? mint.opacity(0.11) : Color.white.opacity(0.045), in: shape)
            .overlay(shape.strokeBorder(selected ? mint.opacity(0.8) : Color.white.opacity(0.055)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.title).accessibilityHint(preset.description)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("Compare Blind with \(mix.master.title)") { compare(with: .preset(preset)) }
                .disabled(selected || busy || pending)
        }
    }

    private func output(_ session: FactoryAudition, _ preview: FactoryPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Output").font(.headline)
                Spacer()
                Text("24-bit WAV").font(.caption).foregroundStyle(.secondary)
            }
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Color.clear.frame(height: 1)
                    Text("Original").foregroundStyle(.secondary)
                    Text(mix.master.title).foregroundStyle(mint)
                }
                metric("Loudness", unit: "LUFS", source: session.sourceLoudness, result: preview.loudness)
                metric("True peak", unit: "dBTP", source: session.sourceTruePeak, result: preview.truePeak)
                metric("Range", unit: "LU", source: session.sourceRange, result: preview.range)
            }
            .font(.callout.monospacedDigit())
            let summary = processingSummary(preview)
            if !summary.isEmpty {
                Text(summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if preview.loudness < preview.targetLUFS - 0.5 {
                Label("Below the \(reading(preview.targetLUFS, "LUFS")) target to limit peak reduction.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(spacing: 9) {
                HStack {
                    Text("Intensity")
                    Spacer()
                    Text("\(Int((settings.intensity * 100).rounded()))%").monospacedDigit()
                }
                Slider(value: $settings.intensity, in: 0.5...1.5, step: 0.05)
                    .accessibilityLabel("Mastering intensity")
                HStack {
                    Text("Target loudness")
                    Spacer()
                    Menu(settings.targetLUFS.map { reading($0, "LUFS") } ?? "Preset") {
                        Button("Preset") { settings.targetLUFS = nil }
                        ForEach(-18 ... -8, id: \.self) { target in
                            Button("\(target) LUFS") { settings.targetLUFS = Double(target) }
                        }
                    }.fixedSize().accessibilityLabel("Target loudness")
                }
                HStack {
                    Text("Peak ceiling")
                    Spacer()
                    Text(reading(settings.ceiling, "dBTP")).monospacedDigit()
                }
                Slider(value: $settings.ceiling, in: -3 ... -1, step: 0.1)
                    .accessibilityLabel("Peak ceiling")
                HStack {
                    Button("Reset") { settings = FactorySettings() }
                        .disabled(settings == FactorySettings())
                    Spacer()
                    if pending { Button("Revert") { settings = session.settings } }
                    Button("Apply") { if let source { render(.adjust(source)) } }
                        .disabled(!pending)
                }
            }.controlSize(.small).disabled(busy)
            if pending {
                Text("Apply to render all presets. You’re hearing the previous render.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(16).background(panel, in: RoundedRectangle(cornerRadius: 10))
    }

    private func metric(_ title: String, unit: String, source: Double, result: Double) -> some View {
        GridRow {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(reading(source, unit)).foregroundStyle(.secondary)
            Text(reading(result, unit)).foregroundStyle(mint)
        }
    }

    private func compare(with track: AuditionTrack) {
        guard !busy, !pending else { return }
        transport.pause()
        mix.setReference(track)
        mix.startBlind()
        savedMessage = nil
        syncMonitor()
    }

    private func choose(_ preset: FactoryPreset) {
        mix.choose(preset)
        savedMessage = nil
        syncMonitor()
    }

    private func syncMonitor() {
        guard let session else { return }
        let level = mix.level(original: session.sourceLoudness, loudness: session.previews.mapValues(\.loudness),
                              sourceTruePeak: session.sourceTruePeak)
        transport.select(mix.listening, level: level)
    }

    private func playback(_ action: () throws -> Void) {
        do { try action() }
        catch { self.error = error.localizedDescription }
    }

    private func seek(_ time: Double) {
        playback {
            let outside = transport.loopRange.map { !$0.contains(time) } ?? false
            try transport.seek(time, clearingLoop: outside)
        }
    }

    private func setLoop(_ range: Range<Double>?) {
        playback { try transport.setLoop(range) }
    }

    private func updateAvailability() {
        handoff.update(busy: busy, blind: blind, pending: pending)
    }

    private func receiveMix() {
        guard visible, let incoming = handoff.take() else { return }
        render(.project(incoming))
    }

    private enum Input {
        case file(URL)
        case project(MasterHandoff.Mix)
        case adjust(MasterSource)
    }

    private func render(_ inputRequest: Input) {
        guard !busy, !blind else { updateAvailability(); return }
        error = nil
        savedMessage = nil
        let adjusting: Bool
        let nextProjectID: UUID?
        switch inputRequest {
        case .adjust:
            adjusting = true
            nextProjectID = projectID
            work = "Updating masters…"
        case .file(let url):
            adjusting = false
            nextProjectID = nil
            work = "Analyzing \(url.lastPathComponent)…"
        case .project(let incoming):
            adjusting = false
            nextProjectID = incoming.projectID
            work = "Bouncing \(incoming.title)…"
        }
        let refreshing = nextProjectID != nil && nextProjectID == projectID
        let options = adjusting || refreshing ? settings : FactorySettings()
        updateAvailability()
        job = Task {
            defer {
                renderProgress = nil
                work = nil
                job = nil
                updateAvailability()
            }
            do {
                try await NativeAudioJobs.shared.run {
                    let input: MasterSource
                    switch inputRequest {
                    case .adjust(let current): input = current
                    case .file(let url): input = try await MasterSource.load(url)
                    case .project(let incoming):
                        input = try await MasterSource.bounce(incoming.song, title: incoming.title,
                                                              range: incoming.range, tail: incoming.tail)
                    }
                    let pcmBytes = input.info.sampleCount * Int64(input.info.channelCount) * 4
                    work = "Analyzing loudness and tonal balance…"
                    let prepared = try await FactoryAudition.prepare(source: input.snapshot, estimatedPCMBytes: pcmBytes,
                                                                     settings: options) { count in
                        if !Task.isCancelled { renderProgress = count }
                    }
                    try Task.checkCancellation()
                    renderProgress = nil
                    work = "Connecting synchronized playback…"
                    job = nil
                    let previous = try await transport.prepare(source: input.snapshot, previews: prepared.previews)
                    // Menu and view closures may keep old values alive after the graph swap.
                    let oldSession = session
                    let oldSource = source
                    meters = nil
                    if !adjusting { monoCheck = false }
                    transport.setMono(monoCheck)
                    projectID = nextProjectID
                    source = input
                    session = prepared
                    Task.detached(priority: .utility) {
                        oldSession?.discardPreviews()
                        if oldSource !== input { oldSource?.discardSnapshot() }
                    }
                    settings = options
                    if !adjusting {
                        let preset = refreshing ? mix.master : prepared.recommended
                        mix = MasterComparison()
                        mix.choose(preset)
                    }
                    syncMonitor()
                    if adjusting {
                        try transport.seek(previous.position)
                        try transport.setLoop(previous.loop)
                        if previous.playing && visible { try transport.toggle() }
                    }
                }
            } catch is CancellationError {
                savedMessage = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private func export(_ preset: FactoryPreset, _ preview: FactoryPreview) {
        guard let source, let session else { return }
        error = nil
        savedMessage = nil
        work = "Preparing WAV…"
        Task {
            defer { work = nil; updateAvailability() }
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

private extension FactoryPreset {
    var icon: String {
        switch self {
        case .balance: "slider.horizontal.3"
        case .preserve: "leaf"
        case .quietLift: "speaker.wave.1"
        case .snap: "bolt"
        case .weight: "waveform.path"
        case .open: "sun.max"
        case .warm: "flame"
        case .wide: "arrow.left.and.right"
        case .center: "arrow.right.and.line.vertical.and.arrow.left"
        case .dense: "square.stack.3d.up"
        case .switchTest: "phone"
        }
    }
}
