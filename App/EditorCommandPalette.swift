import AppKit
import SwiftUI

struct EditorCommand: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let category: String
    let keywords: String
    let shortcut: String
    let disabledReason: String?

    init(id: String, title: String, category: String, keywords: String = "",
         shortcut: String = "", disabledReason: String? = nil) {
        self.id = id
        self.title = title
        self.category = category
        self.keywords = keywords
        self.shortcut = shortcut
        self.disabledReason = disabledReason
    }

    static func recording(_ id: String, in recent: [String]) -> [String] {
        [id] + recent.filter { $0 != id }.prefix(5)
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                     locale: Locale(identifier: "en_US_POSIX")).precomposedStringWithCanonicalMapping
    }

    static func results(_ commands: [Self], query: String, recent: [String]) -> [Self] {
        let tokens = normalize(query).split(whereSeparator: \.isWhitespace).map(String.init)
        let phrase = tokens.joined(separator: " ")
        var ranked = [(command: Self, score: Int, index: Int)]()
        for (index, command) in commands.enumerated() {
            let rank = recent.firstIndex(of: command.id) ?? recent.count
            var score = 0
            if !tokens.isEmpty {
                let title = normalize(command.title)
                let text = normalize([title, command.category, command.keywords, command.shortcut].joined(separator: " "))
                let compact = text.filter { !$0.isWhitespace }
                guard tokens.allSatisfy({ text.contains($0) || compact.contains($0) }) else { continue }
                if title == phrase { score = 0 }
                else if title.hasPrefix(phrase) { score = 1 }
                else if title.contains(phrase) { score = 2 }
                else { score = 3 }
            }
            ranked.append((command, score * (recent.count + 1) + rank, index))
        }
        return ranked.sorted { ($0.score, $0.index) < ($1.score, $1.index) }.map(\.command)
    }

    static func move(_ selection: String?, by delta: Int, in commands: [Self]) -> String? {
        guard !commands.isEmpty else { return nil }
        guard let index = commands.firstIndex(where: { $0.id == selection }) else { return commands.first?.id }
        let count = commands.count
        return commands[(index + delta % count + count) % count].id
    }
}

struct EditorCommandPalette: View {
    let commands: [EditorCommand]
    let run: (String) -> Void

    @AppStorage("editor.commands.recent") private var history = Data()
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection: String?

    var body: some View {
        let recent = (try? JSONDecoder().decode([String].self, from: history)) ?? []
        let rows = EditorCommand.results(commands, query: query, recent: recent)
        let active = rows.first { $0.id == selection } ?? rows.first
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary)
                CommandSearchField(query: $query, move: { delta in
                    selection = EditorCommand.move(active?.id, by: delta, in: rows)
                }, submit: {
                    if let active { execute(active, recent: recent) }
                }, cancel: { dismiss() })
                .frame(height: 26)
                Button("Esc") { dismiss() }.controlSize(.small)
            }.padding(16)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { command in
                            Button { execute(command, recent: recent) } label: {
                                row(command, active: command.id == active?.id,
                                    recent: query.isEmpty && recent.contains(command.id))
                            }
                            .buttonStyle(.plain)
                            .disabled(command.disabledReason != nil)
                            .id(command.id)
                        }
                    }.padding(8)
                }
                .onChange(of: query) { _, _ in
                    selection = rows.first?.id
                    if let first = rows.first { proxy.scrollTo(first.id, anchor: .top) }
                }
                .onChange(of: selection) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
                .overlay {
                    if rows.isEmpty { ContentUnavailableView.search(text: query) }
                }
            }
            Divider()
            HStack(spacing: 16) {
                Text(rows.count == 1 ? "1 command" : "\(rows.count) commands").monospacedDigit()
                Spacer()
                Text("↑ ↓  Navigate")
                Text("↩  Run").foregroundStyle(active?.disabledReason == nil ? Color.mint : Color.secondary)
            }.font(.caption).foregroundStyle(.secondary).padding(12)
        }
        .frame(width: 590, height: 444)
        .environment(\.colorScheme, .dark)
        .onExitCommand { dismiss() }
    }

    private func execute(_ command: EditorCommand, recent: [String]) {
        guard command.disabledReason == nil else { return }
        history = (try? JSONEncoder().encode(EditorCommand.recording(command.id, in: recent))) ?? history
        run(command.id)
    }

    private func row(_ command: EditorCommand, active: Bool, recent: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: recent ? "clock" : "command")
                .foregroundStyle(active ? Color.mint : Color.secondary)
                .accessibilityLabel(recent ? "Recently used" : "Command")
            VStack(alignment: .leading, spacing: 3) {
                Text(command.title).fontWeight(.medium)
                if let reason = command.disabledReason {
                    Text(reason).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            Text(command.category).font(.caption).foregroundStyle(.secondary)
            if !command.shortcut.isEmpty {
                Text(command.shortcut).monospaced()
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.horizontal, 12).frame(minHeight: 36).padding(.vertical, 3)
        .background(Color.mint.opacity(active ? 0.17 : 0), in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }
}

// Route navigation through the field editor so an input method can finish composing first.
private struct CommandSearchField: NSViewRepresentable {
    @Binding var query: String
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                Task { @MainActor [weak self] in self?.window?.makeFirstResponder(self) }
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var field: CommandSearchField
        init(_ field: CommandSearchField) { self.field = field }

        func controlTextDidChange(_ notification: Notification) {
            if let control = notification.object as? NSTextField { field.query = control.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveUp(_:)): field.move(-1)
            case #selector(NSResponder.moveDown(_:)): field.move(1)
            case #selector(NSResponder.insertNewline(_:)): field.submit()
            case #selector(NSResponder.cancelOperation(_:)): field.cancel()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.placeholderString = "Search commands · 명령 검색"
        field.setAccessibilityLabel("Search commands")
        field.font = .systemFont(ofSize: 17)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.field = self
        if field.stringValue != query, field.currentEditor() == nil { field.stringValue = query }
    }
}
