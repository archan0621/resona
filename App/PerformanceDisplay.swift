import Darwin
import SwiftUI

struct ProcessReading {
    let time: TimeInterval
    let cpuSeconds: TimeInterval
    let footprint: UInt64

    static func current() -> Self? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        let time = ProcessInfo.processInfo.systemUptime
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let user = usage.ru_utime
        let system = usage.ru_stime
        let seconds = Double(user.tv_sec + system.tv_sec) + Double(user.tv_usec + system.tv_usec) / 1_000_000
        return Self(time: time, cpuSeconds: seconds, footprint: info.phys_footprint)
    }
}

struct PerformanceHistory {
    struct Sample {
        let time: TimeInterval
        let cpu: Double?
        let memory: Double
    }

    private var previous: ProcessReading?
    private(set) var samples: [Sample] = []
    var current: Sample? { previous == nil ? nil : samples.last }

    mutating func append(_ reading: ProcessReading?) {
        defer { previous = reading }
        guard let reading else { return }
        var cpu: Double?
        if let previous {
            let elapsed = reading.time - previous.time
            let busy = reading.cpuSeconds - previous.cpuSeconds
            if elapsed > 0, elapsed <= 3, busy >= 0 {
                cpu = busy / elapsed * 100
            }
        }
        samples.removeAll { $0.time < reading.time - 60 || $0.time >= reading.time }
        samples.append(Sample(time: reading.time, cpu: cpu, memory: Double(reading.footprint) / 1_048_576))
    }

    static func percent(_ cpu: Double?) -> String {
        cpu.map { String(format: "%.1f%%", $0) } ?? "—"
    }

    static func memory(_ mib: Double?) -> String {
        guard let mib else { return "—" }
        return mib >= 1024 ? String(format: "%.2f GiB", mib / 1024) : String(format: "%.0f MiB", mib)
    }
}


struct PerformanceDisplay: View {
    @State private var history = PerformanceHistory()
    @State private var shown = false

    var body: some View {
        let cpu = PerformanceHistory.percent(history.current?.cpu)
        let memory = PerformanceHistory.memory(history.current?.memory)
        Button { shown.toggle() } label: {
            VStack(spacing: 2) {
                row("CPU", cpu, .cyan)
                row("MEM", memory, .mint)
            }
            .padding(.horizontal, 6)
            .frame(width: 96, height: 36)
            .background(Color(red: 0.035, green: 0.058, blue: 0.074), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(shown ? Color.cyan : .white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .help("App CPU · 100% per core\nApp memory · Physical footprint\nClick for performance history")
        .accessibilityLabel("App performance history")
        .accessibilityValue("CPU \(cpu), memory footprint \(memory)")
        .background {
            if shown { PerformancePanel(history: history, shown: $shown) }
        }
        .task {
            while !Task.isCancelled {
                history.append(.current())
                do { try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(100)) }
                catch { return }
            }
        }
    }

    private func row(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 2) {
            Text(label).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            Spacer(minLength: 0)
            Text(value).font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(color)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
    }
}

private struct PerformancePanel: NSViewRepresentable {
    let history: PerformanceHistory
    @Binding var shown: Bool

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ anchor: Anchor, context: Context) {
        anchor.shown = $shown
        if anchor.host.rootView.history.current?.time != history.current?.time {
            anchor.host.rootView = PerformanceCharts(history: history)
        }
    }

    static func dismantleNSView(_ anchor: Anchor, coordinator: ()) {
        anchor.panel.delegate = nil
        anchor.hide()
    }

    final class Anchor: NSView, NSWindowDelegate {
        var shown: Binding<Bool>?
        let host = NSHostingView(rootView: PerformanceCharts(history: PerformanceHistory()))
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 410, height: 290),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                            backing: .buffered, defer: false)

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            hide()
            guard let window else { return }
            host.sizingOptions = []
            panel.contentView = host
            panel.title = "App Performance"
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.contentMinSize = NSSize(width: 330, height: 225)
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = true
            panel.collectionBehavior = [.fullScreenAuxiliary]
            panel.delegate = self
            let frame = window.frame
            panel.setFrameTopLeftPoint(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.maxY - 95))
            window.addChildWindow(panel, ordered: .above)
            panel.orderFront(nil)
        }

        func hide() {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }

        func windowWillClose(_ notification: Notification) {
            shown?.wrappedValue = false
        }
    }
}

private struct PerformanceCharts: View {
    let history: PerformanceHistory

    var body: some View {
        VStack(spacing: 10) {
            chart("CPU · 100% per core", color: .cyan, floor: 100, value: { $0.cpu }, format: PerformanceHistory.percent)
            chart("Memory · Physical footprint", color: .mint, floor: 1, value: { $0.memory }, format: PerformanceHistory.memory)
            HStack {
                Text("60 s ago")
                Spacer()
                Text(history.current == nil ? "Sample unavailable" : "Current process only")
                Spacer()
                Text("Now")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(red: 0.035, green: 0.058, blue: 0.074))
    }

    private func chart(_ title: String, color: Color, floor: Double,
                       value: (PerformanceHistory.Sample) -> Double?, format: (Double?) -> String) -> some View {
        let points = history.current == nil ? [] : history.samples.map { ($0.time, value($0)) }
        let maximum = max(floor, points.compactMap { $0.1 }.max() ?? 0)
        return VStack(spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Text(format(history.current.flatMap(value))).monospacedDigit().foregroundStyle(color)
            }.font(.system(size: 12, weight: .medium))
            HStack(spacing: 6) {
                VStack(alignment: .trailing) {
                    Text(format(maximum))
                    Spacer()
                    Text("0")
                }.font(.caption2).monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
                Canvas { context, size in
                    var grid = Path()
                    for i in 0...4 {
                        let y = size.height * CGFloat(i) / 4
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    context.stroke(grid, with: .color(.white.opacity(0.15)), lineWidth: 1)
                    guard let now = points.last?.0 else { return }
                    var line = Path()
                    var previous: TimeInterval?
                    for (time, sample) in points {
                        guard let sample else { previous = nil; continue }
                        let point = CGPoint(x: (size.width - 2) * (1 - (now - time) / 60) + 1,
                                            y: (size.height - 4) * (1 - sample / maximum) + 2)
                        if let previous, time - previous <= 3 {
                            line.addLine(to: point)
                        } else {
                            line.move(to: point)
                        }
                        if time == now {
                            context.fill(Path(ellipseIn: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)),
                                         with: .color(color))
                        }
                        previous = time
                    }
                    context.stroke(line, with: .color(color), lineWidth: 1.75)
                }.background(.black.opacity(0.22))
            }
        }
    }
}
