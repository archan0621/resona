import SwiftUI

enum PositionMode: String, CaseIterable {
    case beats = "Beats", time = "Time", both = "Beats & Time"
}

enum BarItem: Int, CaseIterable {
    case shuttle = 1, chord = 2, activity = 4, output = 8, volume = 16, imports = 32, project = 64, performance = 128
    static let defaults = allCases.reduce(0) { $0 | $1.rawValue }

    var title: String {
        switch self {
        case .shuttle: "Rewind and Fast Forward"
        case .chord: "Chord Display"
        case .activity: "MIDI Activity"
        case .output: "Stereo Output Meter"
        case .volume: "Master Volume"
        case .imports: "Import"
        case .project: "Project Menu"
        case .performance: "CPU and Memory"
        }
    }
}

struct BarLayout {
    private var visible = 0

    init(width: CGFloat, items: Int, mode: PositionMode) {
        var room = width - (mode == .beats ? 790 : 828) - (width >= 900 ? 99 : 36)
        func include(_ item: BarItem, _ cost: CGFloat) {
            guard items & item.rawValue != 0, room >= cost else { return }
            visible |= item.rawValue
            room -= cost
        }
        include(.shuttle, 64)
        include(.project, 110)
        include(.output, 120)
        if shows(.output) { include(.volume, 0) }
        include(.chord, 101)
        include(.activity, 107)
        include(.performance, 113)
        include(.imports, 45)
    }

    func shows(_ item: BarItem) -> Bool { visible & item.rawValue != 0 }
}

struct ControlBarSettings: View {
    @Environment(\.dismiss) private var dismiss
    @State var items: Int
    @State var mode: PositionMode
    let apply: (Int, PositionMode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Customize Control Bar").font(.title2.bold())
            Picker("Position", selection: $mode) {
                ForEach(PositionMode.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented)
            Divider()
            ForEach(BarItem.allCases, id: \.self) { item in
                Toggle(item.title, isOn: Binding(get: { items & item.rawValue != 0 }, set: { enabled in
                    if enabled { items |= item.rawValue } else { items &= ~item.rawValue }
                }))
                .disabled(item == .volume && items & BarItem.output.rawValue == 0)
            }
            Text("Some controls hide automatically when the window is narrow.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Restore Defaults") { items = BarItem.defaults; mode = .beats }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply(items, mode); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 440)
    }
}
