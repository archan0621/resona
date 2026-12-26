import SwiftUI

enum TrackHeaderLayout {
    static let standard: CGFloat = 260
    static func width(preferred: CGFloat, available: CGFloat) -> CGFloat {
        let limit = max(185, min(380, available - 480))
        return max(185, min(limit, preferred.isFinite ? preferred.rounded() : standard))
    }
}

private struct TrackHeaderWidthKey: EnvironmentKey {
    static let defaultValue = TrackHeaderLayout.standard
}

extension EnvironmentValues {
    var trackHeaderWidth: CGFloat {
        get { self[TrackHeaderWidthKey.self] }
        set { self[TrackHeaderWidthKey.self] = newValue }
    }
}

struct TrackWidthHandle: View {
    let width: CGFloat
    let available: CGFloat
    @Binding var preferred: Double
    @State private var origin: CGFloat?
    @GestureState private var dragging = false
    @State private var hovering = false

    private func set(_ proposed: CGFloat) {
        preferred = TrackHeaderLayout.width(preferred: proposed, available: available)
    }

    var body: some View {
        Rectangle().fill(hovering || dragging ? Color.accentColor : .black.opacity(0.6))
            .frame(width: hovering || dragging ? 2 : 1)
            .frame(width: 6, alignment: .trailing)
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
            }
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { drag in
                    let base = origin ?? width
                    origin = base
                    set(base + drag.translation.width)
                }
                .onEnded { _ in origin = nil })
            .onChange(of: dragging) { if !dragging { origin = nil } }
            .onTapGesture(count: 2) { preferred = TrackHeaderLayout.standard }
            .help("Drag to resize track headers · Double-click to reset")
            .accessibilityLabel("Track header width")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { direction in set(width + (direction == .increment ? 12 : -12)) }
            .accessibilityAction(named: "Reset width") { preferred = TrackHeaderLayout.standard }
    }
}
