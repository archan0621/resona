import SwiftUI

struct TrackSwitchStyle: ToggleStyle {
    let tint: Color
    @Environment(\.controlSize) private var controlSize

    func makeBody(configuration: Configuration) -> some View {
        let compact = controlSize == .mini
        return Button { configuration.isOn.toggle() } label: {
            configuration.label
                .font(.system(size: compact ? 10 : 11, weight: .semibold))
                .foregroundStyle(configuration.isOn && tint == .yellow ? Color.black : .white)
                .frame(width: compact ? 18 : 20, height: compact ? 16 : 19)
                .background(configuration.isOn ? tint : Color(white: 0.09),
                            in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.13)))
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

struct AudioStemRow: View {
    @Environment(\.trackHeaderWidth) private var headerWidth
    @Binding var stem: AudioStem
    let number: Int
    let peak: () -> StereoPeak
    let tempoMap: MIDITempoMap
    let view: ArrangementViewport
    let height: Double
    let snap: ArrangementSnap
    let division: Int
    let editing: (Bool) -> Void
    let selection: UUID?
    let select: (UUID?) -> Void
    let playhead: Int
    let perform: (UUID, MIDIComposition.AudioAction) -> Void
    let chordTarget: CGRect?
    @Binding var hovering: Bool
    let analyze: (AudioRegion) -> Void
    let relink: () -> Void
    let remove: () -> Void

    @State private var origin = CGPoint.zero
    @State private var dragStart: AudioRegion?
    @State private var edit = AudioRegion.Edit.move
    @State private var editingEnvelope: AudioRegion?
    @State private var trimming: AudioRegion?
    @State private var slicing: AudioRegion?
    private var trackTint: Color { stem.trackColor?.color ?? Color(red: 0.24, green: 0.65, blue: 1) }
    private var grid: AudioFrameGrid { AudioFrameGrid(rate: stem.rate, tempoMap: tempoMap) }

    private func position(_ part: AudioRegion) -> String {
        let length = String(format: "%.3f s", Double(part.visibleFrames) / stem.rate)
        return view.meter.position(part.startTick) + " · " + length
    }

    private var wide: Bool { headerWidth >= 230 }
    private var compact: Bool { height < 60 }
    private var expanded: Bool { height >= 96 }

    private var gainLabel: String {
        stem.volume > 0.0001 ? String(format: "%.1f dB", 20 * log10(stem.volume)) : "−∞ dB"
    }

    private var panLabel: String {
        abs(stem.pan) < 0.01 ? "C" : String(format: "%+.0f", stem.pan * 100)
    }

    private var panControl: some View {
        Slider(value: $stem.pan, in: -1...1, onEditingChanged: editing)
            .accessibilityLabel("Audio Pan").accessibilityValue(panLabel)
            .help("Pan · Use the track menu to reset")
    }

    private var active: Bool { stem.regions.contains { $0.id == selection } }

    private func selectTrack() {
        if !active { select(stem.regions.min { $0.startTick < $1.startTick }?.id) }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if wide {
                let size: CGFloat = compact ? 24 : 28
                Image(systemName: "waveform")
                    .font(.system(size: compact ? 14 : 17, weight: .medium))
                    .foregroundStyle(trackTint)
                    .frame(width: size, height: size)
                    .background(trackTint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .onTapGesture(perform: selectTrack)
                    .accessibilityHidden(true)
            }
            headerControls
            if wide {
                TrackPanKnob(pan: $stem.pan, editing: editing)
            }
        }
        .controlSize(compact ? .mini : .small)
        .font(compact ? .caption2 : .caption)
        .padding(.horizontal, wide ? 8 : 10)
        .frame(width: headerWidth - 1, height: height)
        .background(Color(white: active ? 0.245 : 0.145))
        .overlay(alignment: .leading) {
            if active { Rectangle().fill(trackTint).frame(width: 3) }
        }
    }

    private var headerControls: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 6) {
            HStack(spacing: 5) {
                Button(action: selectTrack) {
                    HStack(spacing: 5) {
                        Text("\(number)").monospacedDigit().foregroundStyle(.secondary)
                        if !wide { Image(systemName: "waveform").foregroundStyle(trackTint) }
                        Text(stem.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Select audio track \(number), \(stem.name)")
                .help(stem.name)
                Menu { trackActions } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Audio Track Options")
            }
            if height >= 120 {
                if let notes = stem.trackNotes, !notes.isEmpty {
                    Label(notes, systemImage: "note.text").lineLimit(1)
                        .foregroundStyle(.secondary).help(notes)
                } else {
                    Text(String(format: "%.3g kHz  ·  %.2f s", stem.rate / 1000, Double(stem.frames) / stem.rate))
                        .monospacedDigit().foregroundStyle(.secondary).help("Source sample rate and duration")
                }
            }
            HStack(spacing: 4) {
                if wide {
                    Toggle("M", isOn: $stem.muted)
                        .toggleStyle(TrackSwitchStyle(tint: .blue))
                        .help("Mute audio").accessibilityLabel("Mute audio")
                    Toggle("S", isOn: $stem.solo)
                        .toggleStyle(TrackSwitchStyle(tint: .yellow))
                        .help("Solo audio").accessibilityLabel("Solo audio")
                    TrackFader(volume: $stem.volume, peak: self.peak(), editing: editing)
                } else {
                    Toggle("M", isOn: $stem.muted).tint(.blue).help("Mute audio")
                        .accessibilityLabel("Mute audio")
                    Toggle("S", isOn: $stem.solo).tint(.yellow).help("Solo audio")
                        .accessibilityLabel("Solo audio")
                    Slider(value: $stem.volume, in: 0...1, onEditingChanged: editing)
                        .tint(trackTint).accessibilityLabel("Audio Volume").accessibilityValue(gainLabel)
                }
                if expanded {
                    Button(gainLabel) { stem.volume = 1 }
                        .buttonStyle(.plain).monospacedDigit().frame(width: 48, alignment: .trailing)
                        .help("Reset volume to 0 dB")
                } else if !wide {
                    panControl.frame(width: 38)
                }
            }.toggleStyle(.button)
            if expanded {
                HStack(spacing: 6) {
                    Text("Pan").foregroundStyle(.secondary)
                    panControl.tint(trackTint)
                    Button(panLabel) { stem.pan = 0 }
                        .buttonStyle(.plain).monospacedDigit().frame(width: 30, alignment: .trailing)
                        .help("Center pan")
                }
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            header
            Rectangle().fill(.white.opacity(0.09)).frame(width: 1)
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle()).onTapGesture { select(nil) }
                ForEach(stem.regions) { part in
                    region(part)
                }
            }
            .frame(width: view.width, height: height)
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { origin = $0 }
            .coordinateSpace(name: stem.id)
            .clipped()
        }
        .frame(height: height)
        .contextMenu { trackActions }
        .sheet(item: $editingEnvelope) { original in
            AudioEnvelopeEditor(stem: stem, region: original) { result in
                if let index = stem.regions.firstIndex(of: original) {
                    stem.regions[index] = result
                    select(result.id)
                }
            }
        }
        .sheet(item: $trimming) { original in
            SilenceTrimEditor(stem: stem, original: original, grid: grid) { result in
                if let index = stem.regions.firstIndex(of: original) {
                    stem.regions[index] = result
                    select(result.id)
                }
            }
        }
        .sheet(item: $slicing) { original in
            TransientSplitEditor(stem: stem, original: original, grid: grid) { ticks in
                stem.splitAtTransients(original, ticks: ticks, grid: grid)
                select(original.id)
            }
        }
        .overlay(alignment: .bottom) { Divider() }
    }

    private func region(_ part: AudioRegion) -> some View {
        let left = view.xForTick(part.startTick)
        let width = view.tickWidth(part.duration(grid))
        let rect = CGRect(x: left, y: 8, width: width, height: height - 16)
        let visible = rect.intersection(CGRect(x: 0, y: 0, width: view.width, height: height))
        return Canvas { context, _ in
            guard !visible.isNull else { return }
            context.translateBy(x: -visible.minX, y: -visible.minY)
            draw(part, in: &context, rect: rect, visible: visible)
        }
        .frame(width: visible.width, height: visible.height)
        .contentShape(Rectangle())
        .onTapGesture { select(part.id) }
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named(stem.id))
            .onChanged { value in
                if dragStart == nil {
                    let point = value.startLocation
                    let grip = min(12, width / 3)
                    edit = .move
                    if point.y >= max(rect.midY, rect.maxY - 21) {
                        if point.x < left + grip { edit = .left }
                        if point.x > rect.maxX - grip { edit = .right }
                    }
                    select(part.id)
                    dragStart = part
                    editing(true)
                }
                guard let start = dragStart, let index = stem.regions.firstIndex(where: { $0.id == start.id }) else { return }
                let location = CGPoint(x: origin.x + value.location.x, y: origin.y + value.location.y)
                hovering = edit == .move && chordTarget?.contains(location) == true
                if hovering {
                    if stem.regions[index] != start { stem.regions[index] = start }
                    return
                }
                let ticks = start.startTick..<(start.startTick + start.duration(grid))
                let anchor = edit == .right ? ticks.upperBound : ticks.lowerBound
                let delta = view.tickDelta(value.translation.width, from: anchor, snap: snap, division: division)
                let leading = edit == .left
                let fixed = leading ? ticks.upperBound - 1 : ticks.lowerBound
                let step = view.step(at: fixed, snap: snap, division: division)
                let minimum = view.meter.trimMinimum(in: ticks, leading: leading, step: step)
                stem.regions[index] = start.edited(edit, by: delta, grid: grid, frames: stem.frames,
                                                   bars: view.bars, minimum: minimum, meter: view.meter)
            }
            .onEnded { _ in
                guard let original = dragStart else { return }
                let dropped = hovering
                hovering = false
                dragStart = nil
                editing(false)
                if dropped { analyze(original) }
            })
        .contextMenu {
            Button("Region Gain & Fades…") { editingEnvelope = part }
            Button("Trim Silence…") { trimming = part }
            Button("Split at Transients…") { slicing = part }
            Button("Analyze Chords & Key…") { analyze(part) }
            Divider()
            Button("Split at Playhead    ⌘T") { perform(part.id, .split(playhead)) }
                .disabled(playhead <= part.startTick || playhead >= part.startTick + part.duration(grid))
            Button("Repeat Region    ⌘R") { perform(part.id, .duplicate) }
            Button("Restore Full Audio") { perform(part.id, .restore) }
                .disabled(part.firstFrame == 0 && part.endFrame == stem.frames)
            Button("Move to Project Start") {
                if let index = stem.regions.firstIndex(where: { $0.id == part.id }) {
                    stem.regions[index].startTick = 0
                    select(part.id)
                }
            }
            Button("Delete Audio Region", role: .destructive) { perform(part.id, .delete) }
            Divider()
            actions
        }
        .accessibilityLabel("Audio region \(stem.name)")
        .accessibilityValue(position(part))
        .help("Drag to move · Drag lower corners to trim · Right-click for region options")
        .offset(x: visible.isNull ? 0 : visible.minX, y: 8)
        .zIndex(selection == part.id ? 1 : 0)
    }

    private func draw(_ part: AudioRegion, in context: inout GraphicsContext, rect: CGRect, visible: CGRect) {
        let outline = Path(roundedRect: rect, cornerRadius: 5)
        let color = stem.muted ? Color.gray : trackTint
        context.fill(outline, with: .color(color.opacity(selection == part.id ? 0.65 : 0.32)))
        context.stroke(outline, with: .color(selection == part.id ? .white : color), lineWidth: selection == part.id ? 2 : 1)
        let gain = part.envelope?.gainDB ?? 0
        let multiplier = pow(10.0, Double(gain) / 20)
        let label = gain == 0 ? stem.name : String(format: "%+.1f dB · ", gain) + stem.name
        let title = dragStart?.id == part.id ? position(part) : label
        let showTitle = visible.width > 32 && (rect.height >= 38 || dragStart?.id == part.id)
        if showTitle {
            context.draw(Text(title).font(.system(size: 10, weight: .semibold)).foregroundColor(.white),
                         in: CGRect(x: visible.minX + 5, y: rect.minY + 3, width: visible.width - 10, height: 14))
        }
        let titleHeight = showTitle ? 14.0 : 0.0
        let center = rect.midY + titleHeight / 2
        let framesPerPeak = Double((stem.frames + 4095) / 4096)
        let mapping = grid
        let offset = Double(part.firstFrame) - mapping.frames(at: Double(part.startTick))
        func bin(_ x: Double) -> Double {
            let tick = view.tick(at: x)
            let frame = offset + mapping.frames(at: tick)
            return min(Double(part.endFrame), max(Double(part.firstFrame), frame)) / framesPerPeak
        }
        var waveform = Path()
        var curve = Path()
        let fading = part.fadeFrames(leading: true) > 0 || part.fadeFrames(leading: false) > 0
        var previous = bin(visible.minX)
        for x in stride(from: visible.minX, to: visible.maxX, by: 1) {
            let first = Int(previous)
            previous = bin(x + 1)
            let end = min(stem.peaks.count, Int(ceil(previous)))
            guard first < end else { continue }
            let peak = Double(stem.peaks[first..<end].max() ?? 0) / 255
            let frame = min(part.endFrame - 1, Int64(bin(x) * framesPerPeak))
            let factor = Double(part.envelope?.factor(at: frame) ?? 1)
            let amplitude = max(0.5, min(1, peak * factor * multiplier) * (rect.height - titleHeight - 8) / 2)
            if fading {
                let point = CGPoint(x: x, y: rect.maxY - 3 - factor * (rect.height - titleHeight - 6))
                if curve.isEmpty { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            waveform.move(to: CGPoint(x: x, y: center - amplitude))
            waveform.addLine(to: CGPoint(x: x, y: center + amplitude))
        }
        context.stroke(waveform, with: .color(.white.opacity(stem.muted ? 0.38 : 0.88)), lineWidth: 1)
        if fading { context.stroke(curve, with: .color(.yellow.opacity(0.9)), lineWidth: 1.4) }
        if rect.width > 12 {
            for x in [rect.minX + 3, rect.maxX - 5] {
                let grip = CGRect(x: x, y: rect.maxY - 15, width: 2, height: 12)
                context.fill(Path(roundedRect: grip, cornerRadius: 1), with: .color(.white.opacity(0.8)))
            }
        }
    }

    @ViewBuilder
    private var trackActions: some View {
        TrackColorMenu(value: $stem.trackColor)
        if let region = stem.regions.first(where: { $0.id == selection }) ?? (stem.regions.count == 1 ? stem.regions.first : nil) {
            Button("Region Gain & Fades…") { editingEnvelope = region }
            Button("Trim Silence…") { trimming = region }
            Button("Split at Transients…") { slicing = region }
            Button("Analyze Selected Audio…") { analyze(region) }
        }
        actions
    }

    @ViewBuilder
    private var actions: some View {
        if stem.regions.isEmpty {
            Button("Restore Full Audio") {
                stem.regions = [AudioRegion(startTick: 0, firstFrame: 0, endFrame: stem.frames)]
            }.disabled(stem.frames > grid.frame(at: view.meter.tick(atBar: view.bars)))
        }
        Button("Center Pan") { stem.pan = 0 }
        Button("Relink Audio File…", action: relink)
        Divider()
        Button("Remove Audio Track", role: .destructive, action: remove)
    }
}

private struct AudioEnvelopeEditor: View {
    let stem: AudioStem
    private var rate: Double { stem.rate }
    @State var region: AudioRegion
    @State private var target = -1.0
    @State private var scan: Task<Void, Never>?
    @State private var reading: AudioStem.PeakNormalization?
    @State private var errorMessage: String?
    let apply: (AudioRegion) -> Void

    @Environment(\.dismiss) private var dismiss
    private var limit: Double {
        min(10, Double(min(region.visibleFrames, AudioEnvelope.maximumFrames)) / rate)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Region Gain & Fades").font(.title2.bold())
            Text(stem.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Canvas { context, size in
                var path = Path()
                for x in 0...Int(size.width) {
                    let progress = Double(x) / max(1, size.width)
                    let frame = region.firstFrame + Int64((Double(region.visibleFrames - 1) * progress).rounded())
                    let factor = Double(region.envelope?.factor(at: frame) ?? 1)
                    let point = CGPoint(x: Double(x), y: size.height * (1 - factor))
                    if x == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(.mint), lineWidth: 2)
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.addLine(to: CGPoint(x: 0, y: size.height))
                path.closeSubpath()
                context.fill(path, with: .color(.mint.opacity(0.15)))
            }.frame(height: 62).padding(8).background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 6))
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Gain").gridColumnAlignment(.leading)
                    Slider(value: Binding(
                        get: { region.envelope?.gainDB ?? 0 },
                        set: { value in
                            clearReading()
                            applyGain(value)
                        }), in: -60...12, step: 0.5).accessibilityLabel("Region gain")
                    Text(String(format: "%+.1f dB", region.envelope?.gainDB ?? 0)).gridColumnAlignment(.trailing)
                }
                fade(leading: true)
                fade(leading: false)
            }.monospacedDigit().disabled(scan != nil)
            Text("Linear fades follow the source audio. Overlapping fades combine.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("Peak target")
                Slider(value: $target, in: -36...0, step: 0.5)
                    .accessibilityLabel("Target sample peak").disabled(scan != nil)
                    .onChange(of: target) { clearReading() }
                Text(String(format: "%.1f dBFS", target)).monospacedDigit()
                if let scan {
                    ProgressView().controlSize(.small)
                    Button("Stop") { scan.cancel() }
                } else {
                    Button("Normalize") { normalize() }
                        .help("Calculate gain from the highest sample in this region after fades")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                if let reading {
                    Text(String(format: "Sample peak %.2f → %.2f dBFS", reading.peakDB, reading.resultDB))
                        .monospacedDigit().foregroundStyle(.mint)
                    if reading.limited {
                        Text("Target beyond the −60 to +12 dB gain range. Using the nearest available gain.")
                            .foregroundStyle(.orange)
                    }
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.orange)
                } else {
                    Text(scan == nil ? "Measures after fades, before track effects and mixing."
                         : "Measuring region samples…").foregroundStyle(.secondary)
                }
            }.font(.caption).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Button("Reset") { region.envelope = nil; clearReading() }.disabled(scan != nil)
                Spacer()
                Button("Cancel") { scan?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply(region); dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(scan != nil)
            }
        }
        .onDisappear { scan?.cancel() }
        .tint(.mint).padding(22).frame(width: 460).environment(\.colorScheme, .dark)
    }

    private func clearReading() {
        reading = nil
        errorMessage = nil
    }

    private func applyGain(_ value: Float) {
        var envelope = region.envelope ?? AudioEnvelope()
        envelope.gainDB = value
        region.envelope = envelope == AudioEnvelope() ? nil : envelope
    }

    private func normalize() {
        guard scan == nil else { return }
        clearReading()
        scan = Task {
            defer { scan = nil }
            do {
                let result = try await stem.normalization(for: region, targetDB: target)
                try Task.checkCancellation()
                applyGain(result.gainDB)
                reading = result
            } catch is CancellationError {
                return
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func fade(leading: Bool) -> some View {
        let title = leading ? "Fade in" : "Fade out"
        let seconds = Double(region.fadeFrames(leading: leading)) / rate
        return GridRow {
            Text(title)
            Slider(value: Binding(get: { sqrt(min(1, seconds / limit)) }, set: { value in
                clearReading()
                region.setFade(leading: leading, frames: Int64((value * value * limit * rate).rounded()))
            }), in: 0...1).accessibilityLabel(title)
                .accessibilityValue(String(format: "%.3f seconds", seconds))
            Text(String(format: "%.3f s", seconds))
        }
    }
}

private struct SilenceTrimEditor: View {
    let stem: AudioStem
    let original: AudioRegion
    let grid: AudioFrameGrid
    let apply: (AudioRegion) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var threshold = -50.0
    @State private var padding = 20.0
    @State private var measuredAt: Double?
    @State private var signal: Range<Int64>?
    @State private var failure: String?

    private var preview: AudioRegion? {
        guard measuredAt == threshold, let signal else { return nil }
        let frames = Int64(ceil(padding * stem.rate / 1000))
        return original.trimmingSilence(around: signal, padding: frames, grid: grid)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Trim Silence").font(.title2.bold())
            Text(stem.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Threshold").gridColumnAlignment(.leading)
                    Slider(value: $threshold, in: -96...0, step: 1).accessibilityLabel("Silence threshold")
                    Text(String(format: "%.0f dBFS", threshold)).gridColumnAlignment(.trailing)
                }
                GridRow {
                    Text("Padding")
                    Slider(value: $padding, in: 0...500, step: 1).accessibilityLabel("Padding per edge")
                    Text(String(format: "%.0f ms", padding))
                }
            }.monospacedDigit()
            Text("Uses the source signal before gain and fades. Keeps pauses inside the region and preserves timing.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            if measuredAt != threshold {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Scanning samples…")
                }
            } else if let preview {
                if preview == original {
                    Text("No silence to trim with these settings.").foregroundStyle(.secondary)
                } else {
                    let before = Double(preview.firstFrame - original.firstFrame) / stem.rate
                    let after = Double(original.endFrame - preview.endFrame) / stem.rate
                    Text(String(format: "Remove %.4f s from start · %.4f s from end", before, after))
                        .monospacedDigit().foregroundStyle(.mint)
                }
            } else {
                Text(failure ?? "Entire region below threshold. Try a lower threshold.").foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Trim") {
                    if let preview { apply(preview); dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(preview == nil || preview == original)
            }
        }
        .task(id: threshold) { [threshold] in
            do {
                try await Task.sleep(for: .milliseconds(180))
                let detected = try await stem.signalRange(for: original, thresholdDB: threshold)
                try Task.checkCancellation()
                signal = detected
                failure = nil
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                signal = nil
                failure = error.localizedDescription
            }
            measuredAt = threshold
        }
        .tint(.mint).padding(22).frame(width: 460).environment(\.colorScheme, .dark)
    }
}

private struct TransientSplitEditor: View {
    let stem: AudioStem
    let original: AudioRegion
    let grid: AudioFrameGrid
    let apply: ([Int]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sensitivity = 60.0
    @State private var separation = 80.0
    @State private var events: [AudioStem.Transient]?
    @State private var failure: String?

    var body: some View {
        let ticks = original.transientCuts(events ?? [], sensitivity: sensitivity,
                                          separationFrames: Int64(ceil(separation * stem.rate / 1000)), grid: grid)
        let tooMany = ticks.count > AudioRegion.maximumTransientCuts
        VStack(alignment: .leading, spacing: 14) {
            Text("Split at Transients").font(.title2.bold())
            Text(stem.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            waveform(tooMany ? [] : ticks)
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Sensitivity").gridColumnAlignment(.leading)
                    Slider(value: $sensitivity, in: 0...100, step: 1).accessibilityLabel("Transient sensitivity")
                    Text(String(format: "%.0f%%", sensitivity)).gridColumnAlignment(.trailing)
                }
                GridRow {
                    Text("Min. separation")
                    Slider(value: $separation, in: 10...500, step: 5).accessibilityLabel("Minimum separation")
                    Text(String(format: "%.0f ms", separation))
                }
            }.monospacedDigit()
            Text("Detects sudden rises in the source audio. Minimum separation also protects both ends of the region.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            if let failure {
                Text(failure).foregroundStyle(.orange)
            } else if events == nil {
                HStack { ProgressView().controlSize(.small); Text("Scanning for attacks…") }
            } else if tooMany {
                Text("Over \(AudioRegion.maximumTransientCuts) cuts. Increase separation or lower sensitivity.")
                    .foregroundStyle(.orange)
            } else if ticks.isEmpty {
                Text("No cuts at these settings.").foregroundStyle(.secondary)
            } else {
                Text("Cuts  \(ticks.count)     ·     Regions  \(ticks.count + 1)").foregroundStyle(.mint).monospacedDigit()
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Split") { apply(ticks); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(ticks.isEmpty || tooMany)
            }
        }
        .task {
            do { events = try await stem.transients(for: original) }
            catch is CancellationError { return }
            catch { failure = error.localizedDescription }
        }
        .tint(.mint).padding(22).frame(width: 480).environment(\.colorScheme, .dark)
    }

    private func waveform(_ ticks: [Int]) -> some View {
        Canvas { context, size in
            let bucket = (stem.frames + 4095) / 4096
            let scale = size.width / Double(original.visibleFrames)
            var peaks = Path()
            for bin in stem.peaks.indices {
                let start = max(original.firstFrame, Int64(bin) * bucket)
                let end = min(original.endFrame, Int64(bin + 1) * bucket)
                guard start < end else { continue }
                let height = max(1, Double(stem.peaks[bin]) * size.height / 255)
                peaks.addRect(CGRect(x: Double(start - original.firstFrame) * scale, y: (size.height - height) / 2,
                                     width: Double(end - start) * scale, height: height))
            }
            context.fill(peaks, with: .color(.secondary))
            var markers = Path()
            for tick in ticks {
                let x = Double(original.frame(at: tick, grid: grid) - original.firstFrame) * scale
                markers.move(to: CGPoint(x: x, y: 0))
                markers.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(markers, with: .color(.mint), lineWidth: 1.5)
        }.frame(height: 74).padding(6).background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 6))
    }
}
