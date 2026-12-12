import SwiftUI

struct AudioStemRow: View {
    @Binding var stem: AudioStem
    let number: Int
    let bpm: Int
    let view: ArrangementViewport
    let height: Double
    let step: Int
    let editing: (Bool) -> Void
    let relink: () -> Void
    let remove: () -> Void

    @State private var dragStart: Int?
    private let blue = Color(red: 0.24, green: 0.65, blue: 1)
    private var duration: Int { stem.durationTicks(bpm: bpm) }
    private var position: String {
        let beat = stem.startTick / MIDIComposition.ticksPerBeat
        let tick = stem.startTick % MIDIComposition.ticksPerBeat
        return "\(beat / 4 + 1).\(beat % 4 + 1)" + (tick == 0 ? "" : " +\(tick)t")
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    Text("\(number)").foregroundStyle(.secondary)
                    Image(systemName: "waveform").foregroundStyle(blue)
                    Text(stem.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Menu { actions } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("Audio Track Options")
                }
                HStack(spacing: 4) {
                    Toggle("M", isOn: $stem.muted).tint(.blue).help("Mute audio")
                    Toggle("S", isOn: $stem.solo).tint(.yellow).help("Solo audio")
                    Slider(value: $stem.volume, in: 0...1, onEditingChanged: editing)
                        .tint(blue).accessibilityLabel("Audio Volume")
                    Slider(value: $stem.pan, in: -1...1, onEditingChanged: editing)
                        .frame(width: 38).accessibilityLabel("Audio Pan")
                        .help("Pan · Use the track menu to reset")
                }
                .toggleStyle(.button)
            }
            .controlSize(.small)
            .font(.caption)
            .padding(.horizontal, 10)
            .frame(width: 184, height: height)
            .background(Color(red: 0.12, green: 0.15, blue: 0.21))
            Rectangle().fill(.white.opacity(0.09)).frame(width: 1)
            Canvas { context, size in
                let left = view.xForTick(stem.startTick)
                let width = view.tickWidth(duration)
                let rect = CGRect(x: left, y: 8, width: width, height: size.height - 16)
                let visible = rect.intersection(CGRect(origin: .zero, size: size))
                guard !visible.isNull, visible.width > 0 else { return }
                let outline = Path(roundedRect: rect, cornerRadius: 5)
                let color = stem.muted ? Color.gray : blue
                context.fill(outline, with: .color(color.opacity(0.32)))
                context.stroke(outline, with: .color(color.opacity(0.9)))
                let title = dragStart == nil ? stem.name : position + "    " + stem.name
                if visible.width > 32 {
                    context.draw(Text(title).font(.system(size: 10, weight: .semibold)).foregroundColor(.white),
                                 in: CGRect(x: visible.minX + 5, y: rect.minY + 3, width: visible.width - 10, height: 14))
                }
                let center = rect.midY + 7
                let scale = Double(stem.peaks.count) / width
                var waveform = Path()
                for x in stride(from: visible.minX, to: visible.maxX, by: 1) {
                    let first = max(0, Int((x - left) * scale))
                    let end = min(stem.peaks.count, Int(ceil((x + 1 - left) * scale)))
                    guard first < end else { continue }
                    let peak = Double(stem.peaks[first..<end].max() ?? 0) / 255
                    let amplitude = max(0.5, peak * (rect.height - 22) / 2)
                    waveform.move(to: CGPoint(x: x, y: center - amplitude))
                    waveform.addLine(to: CGPoint(x: x, y: center + amplitude))
                }
                context.stroke(waveform, with: .color(.white.opacity(stem.muted ? 0.38 : 0.88)), lineWidth: 1)
            }
            .frame(width: view.width, height: height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .local)
                .onChanged { value in
                    if dragStart == nil {
                        guard (view.xForTick(stem.startTick)...view.xForTick(stem.startTick + duration))
                            .contains(value.startLocation.x) else { return }
                        dragStart = stem.startTick
                        editing(true)
                    }
                    guard let start = dragStart else { return }
                    let tick = start + view.tickDelta(value.translation.width, step: step)
                    stem.startTick = max(0, min(view.bars * MIDIComposition.ticksPerBar - duration, tick))
                }
                .onEnded { _ in
                    if dragStart != nil { dragStart = nil; editing(false) }
                })
            .accessibilityLabel("Audio region \(stem.name)")
            .accessibilityValue(position)
            .help("Drag to position the audio region · Right-click for track options")
        }
        .frame(height: height)
        .contextMenu { actions }
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder
    private var actions: some View {
        Button("Move to Project Start") { stem.startTick = 0 }
        Button("Center Pan") { stem.pan = 0 }
        Button("Relink Audio File…", action: relink)
        Divider()
        Button("Remove Audio Track", role: .destructive, action: remove)
    }
}
