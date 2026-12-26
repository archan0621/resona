import SwiftUI

enum TrackZoom {
    static let range = 40.0...144.0
    static let defaultHeight = 76.0
    private static let step = 12.0

    static func adjusted(_ height: Double, by steps: Int) -> Double {
        let value = height.isFinite ? height : defaultHeight
        return min(range.upperBound, max(range.lowerBound, (value + Double(steps) * step).rounded()))
    }

    /// Round down so the last track stays fully visible when the controls allow it.
    static func fitted(availableHeight: Double, trackCount: Int) -> Double? {
        guard availableHeight.isFinite, availableHeight > 0, trackCount > 0 else { return nil }
        return adjusted((availableHeight / Double(trackCount)).rounded(.down), by: 0)
    }

    static func fraction(_ height: Double) -> Double {
        (adjusted(height, by: 0) - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    static func height(at fraction: Double) -> Double {
        adjusted(range.lowerBound + fraction * (range.upperBound - range.lowerBound), by: 0)
    }
}

struct TrackZoomControl: View {
    @Binding var height: Double
    let availableHeight: Double
    let trackCount: Int

    private var fit: Double? {
        TrackZoom.fitted(availableHeight: availableHeight, trackCount: trackCount)
    }

    var body: some View {
        HStack(spacing: 2) {
            Button {
                if let fit { height = fit }
            } label: {
                Image(systemName: "arrow.up.and.down")
                    .frame(width: 18, height: 20).contentShape(Rectangle())
            }
            .disabled(fit == nil)
            .accessibilityLabel("Fit tracks vertically")
            .help(availableHeight < TrackZoom.range.lowerBound * Double(trackCount)
                  ? "Show as many tracks as possible at minimum height" : "Fit all tracks vertically")
            stepButton(-1)
            slider
            stepButton(1)
        }
        .buttonStyle(.plain)
        .font(.system(size: 10, weight: .semibold))
        .frame(height: 20)
    }

    private func stepButton(_ step: Int) -> some View {
        let increase = step > 0
        return Button {
            height = TrackZoom.adjusted(height, by: step)
        } label: {
            Image(systemName: increase ? "plus" : "minus")
                .frame(width: 16, height: 20).contentShape(Rectangle())
        }
        .buttonRepeatBehavior(.enabled)
        .disabled(TrackZoom.adjusted(height, by: step) == height)
        .accessibilityLabel(increase ? "Increase track height" : "Decrease track height")
        .help(increase ? "Increase track height (⌘↓)" : "Decrease track height (⌘↑)")
    }

    private var slider: some View {
        GeometryReader { proxy in
            let span = max(1, proxy.size.width - 10)
            let position = span * TrackZoom.fraction(height)
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.5)).frame(height: 4)
                Capsule().fill(.tint).frame(width: position + 5, height: 4)
                Circle().fill(.white).frame(width: 10, height: 10)
                    .shadow(color: .black.opacity(0.4), radius: 1, y: 1)
                    .offset(x: position)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                height = TrackZoom.height(at: (value.location.x - 5) / span)
            })
            .simultaneousGesture(TapGesture(count: 2).onEnded { height = TrackZoom.defaultHeight })
        }
        .frame(minWidth: 40)
        .help("Track height · \(Int(height)) pt · Double-click to reset")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Track height")
        .accessibilityValue("\(Int(height)) points")
        .accessibilityAdjustableAction { direction in
            height = TrackZoom.adjusted(height, by: direction == .increment ? 1 : -1)
        }
        .accessibilityAction(named: "Reset track height") { height = TrackZoom.defaultHeight }
    }
}
